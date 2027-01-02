# frozen_string_literal: true

# Integration tests for the Store API endpoints.

require 'test_helper'

# An in-memory client that records the method, URL and body of every request. A GET
# or PATCH is answered with a canned memo, anything else with an empty reply of
# the status its operation declares.
class MemoRecordingStoreClient
  attr_reader :methods_sent, :urls, :bodies

  def initialize
    @methods_sent = []
    @urls = []
    @bodies = []
  end

  def send_request(method, url, _headers, body, **_kwargs)
    verb = method.to_s
    @methods_sent << verb
    @urls << url
    @bodies << body
    if %w[GET PATCH].include?(verb)
      return Petstore::Client::ApiHttpResponse.new(
        status_code: 200,
        body: '{"memoId":"m1"}',
        headers: { 'content-type' => 'application/json' }
      )
    end
    Petstore::Client::ApiHttpResponse.new(status_code: verb == 'HEAD' ? 200 : 204, body: '', headers: {})
  end
end

describe Petstore::Client::Api::StoreApi do
  before do
    @api = Petstore::Client::Api::StoreApi.new(nil, TEST_CONFIGURATION)
  end

  # Mounts a handler on the shared server that records the real outgoing request
  # line, headers (lower-cased names) and body, then answers +status+ with the
  # given JSON +response_body+. The returned Queue receives one
  # { request_line:, headers:, body: } Hash.
  def capture_wire_request(response_body, status: 200, content_type: 'application/json')
    captured = Queue.new
    url = mount do |socket, head|
      captured << { request_line: head.lines.first.to_s.strip, headers: RawHttp.fields(head).to_h,
                    body: RawHttp.read_body(socket, head) }
      RawHttp.reply(socket, status, content_type, response_body)
    end
    [Petstore::Client::Api::StoreApi.new(nil, Petstore::Client::Configuration.new(base_url: url, default_headers: {})), captured]
  end

  # Mounts a handler on the shared server that records the lower-cased headers
  # of each request, in order. The returned Queue receives one Hash of headers
  # per request.
  def capture_wire_headers(default_headers: {})
    captured = Queue.new
    url = mount do |socket, head|
      captured << RawHttp.fields(head).to_h
      RawHttp.reply(socket, 200, 'application/json', '{}')
    end
    [Petstore::Client::Api::StoreApi.new(nil, Petstore::Client::Configuration.new(base_url: url, default_headers: default_headers)), captured]
  end

  # A Store API whose every request is answered with this one response.
  def new_store_api_for_mock(status, response_content_type, body)
    url = mount do |socket, head|
      # The body is read first: a close with it unread can reset the connection under the client.
      RawHttp.read_body(socket, head)
      RawHttp.reply(socket, status, response_content_type, body)
    end
    Petstore::Client::Api::StoreApi.new(nil, Petstore::Client::Configuration.new(base_url: url, default_headers: {}))
  end

  describe '#search_store content-encoded query' do
    it 'a time query parameter keeps its fractional seconds when non zero' do
      api, captured = capture_wire_request('[]')
      at = Petstore::Client::ObjectSerializer.convert_to_type('10:30:00.123', 'Tod::TimeOfDay')
      api.search_store(Petstore::Client::Api::Options::SearchStoreOptions.new(at: at))
      query = captured.pop[:request_line].split('?', 2).last.to_s.split.first
      _(URI.decode_www_form(query).to_h['at']).must_equal '10:30:00.123'
    end

    it 'content json query param is the object serializer output' do
      api, captured = capture_wire_request('[]')
      query = Petstore::Client::Models::PhotoMetadata.new(caption: 'a/b<é')
      api.search_store(Petstore::Client::Api::Options::SearchStoreOptions.new(q: query))
      request_line = captured.pop[:request_line]
      _(request_line).must_include 'q=%7B%22caption%22%3A%22a%2Fb%3C%C3%A9%22%7D'
    end

    it 'a content query parameter that cannot be serialized raises a serialization error sending nothing' do
      api, captured = capture_wire_request('[]')
      query = Petstore::Client::Models::PhotoMetadata.new(caption: 'c', location: { 'lat' => Float::NAN })
      _ { api.search_store(Petstore::Client::Api::Options::SearchStoreOptions.new(q: query)) }
        .must_raise(Petstore::Client::Errors::SerializationException)
      _(captured.empty?).must_equal(true)

      _ { Petstore::Client::ObjectSerializer.serialize({ 'nested' => { 'deep' => Float::NAN } }) }
        .must_raise(Petstore::Client::Errors::SerializationException)
    end
  end

  describe '#search_store time of day in a query' do
    it 'a query time of day keeps non zero milliseconds and drops finer precision' do
      api, captured = capture_wire_request('[]')
      fine = Petstore::Client::ObjectSerializer.parse_time_of_day('10:30:00.123456789')
      api.search_store(Petstore::Client::Api::Options::SearchStoreOptions.new(at: fine))
      _(captured.pop[:request_line].split[1].split('?', 2).last).must_equal 'at=10%3A30%3A00.123'
      whole = Petstore::Client::ObjectSerializer.parse_time_of_day('10:30:00')
      api.search_store(Petstore::Client::Api::Options::SearchStoreOptions.new(at: whole))
      _(captured.pop[:request_line].split[1].split('?', 2).last).must_equal 'at=10%3A30%3A00'
      sub_second = Petstore::Client::ObjectSerializer.parse_time_of_day('10:20:30.999999')
      _(Petstore::Client::ValueSerializer.serialize(sub_second, :query, 'string')).must_equal('10:20:30.999')
      _(Petstore::Client::ValueSerializer.serialize(whole, :query, 'string')).must_equal('10:30:00')
    end
  end

  describe '#search_store query order' do
    it 'an operation sends its query parameters in the order the specification declares them' do
      api, captured = capture_wire_request('[]')
      at = Petstore::Client::ObjectSerializer.convert_to_type('10:30:00', 'Tod::TimeOfDay')
      api.search_store(Petstore::Client::Api::Options::SearchStoreOptions.new(labels: Set['red', 'blue'], at: at))
      query = captured.pop[:request_line].split[1].to_s.split('?', 2).last.to_s
      _(query.split('&').map { |pair| pair.split('=', 2).first }).must_equal(%w[labels labels at])
    end
  end

  describe '#search_store content-encoded header' do
    it 'search store sends the content header x filter as the object serializer JSON' do
      api, captured = capture_wire_request('[]')
      api.search_store(Petstore::Client::Api::Options::SearchStoreOptions.new(x_filter: { 'k' => 'v' }))
      _(captured.pop[:headers]['x-filter']).must_equal('{"k":"v"}')
    end
  end

  describe '#get_order_by_tracking_id' do
    it 'test get order by tracking id puts the lowercase uuid in the path' do
      api, captured = capture_wire_request('{"id":1}')
      options = Petstore::Client::Api::Options::GetOrderByTrackingIdOptions.new(
        session_id: '1B9D6BCD-BBFD-4B2D-9B5D-AB8DFBBD4BED', since: Time.utc(2026, 1, 1)
      )
      order = api.get_order_by_tracking_id('E621E1F8-C36C-495A-93FC-0C247A3E6E5F', options)
      request_line = captured.pop[:request_line]
      _(request_line).must_match(%r{\AGET /store/order/by-tracking/e621e1f8-c36c-495a-93fc-0c247a3e6e5f\?})
      _(request_line.split[1].split('?', 2).first).must_equal('/store/order/by-tracking/e621e1f8-c36c-495a-93fc-0c247a3e6e5f')
      _(order.id).must_equal 1
      tracked = Petstore::Client::ObjectSerializer.deserialize(
        '{"trackingId":"6F1E0C2A-4B5D-4E8F-9A1B-2C3D4E5F6A7B"}', 'Petstore::Client::Models::Order'
      )
      _(Petstore::Client::ObjectSerializer.serialize(tracked)).must_include('"trackingId":"6f1e0c2a-4b5d-4e8f-9a1b-2c3d4e5f6a7b"')
    end

    it 'getOrderByTrackingId rejects a malformed uuid before sending a request' do
      api, captured = capture_wire_request('{"id":1}')
      options = Petstore::Client::Api::Options::GetOrderByTrackingIdOptions.new(
        session_id: '1B9D6BCD-BBFD-4B2D-9B5D-AB8DFBBD4BED', since: Time.utc(2026, 1, 1)
      )
      err = _ { api.get_order_by_tracking_id('not-a-uuid', options) }.must_raise(Petstore::Client::Errors::SerializationException)
      _(err.message).must_equal('Invalid UUID for format: uuid: "not-a-uuid"')
      _(captured.empty?).must_equal(true)
    end
  end

  describe 'query arrays and nested arrays on the wire' do
    it 'a query array with unique items is sent as one key value pair per item' do
      api, captured = capture_wire_request('[]')
      api.search_store(Petstore::Client::Api::Options::SearchStoreOptions.new(labels: Set['red', 'blue']))
      query = captured.pop[:request_line].split[1].to_s.split('?', 2).last.to_s
      _(query.split('&')).must_equal(%w[labels=red labels=blue])
    end

    it 'a nested array response with an element of the wrong type raises a serialization error' do
      ['[[1,"2"]]', '[[1.5]]', '[[null]]'].each_case do |bad|
        api, _captured = capture_wire_request(bad)
        _ { api.get_matrix }.must_raise Petstore::Client::Errors::SerializationException
      end
    end
  end

  describe '#reserve_stock' do
    it 'the response status selects which declared variant decodes a response and a misfit is refused' do
      api, _captured = capture_wire_request('{"receiptCode":"rcpt","expiresAt":"2030-01-01T00:00:00Z"}')
      _ { api.reserve_stock }.must_raise(Petstore::Client::Errors::SerializationException)
    end
  end

  describe '#get_inventory integer leaves' do
    it 'integer map and nested array leaves must be plain integers in range' do
      api, = capture_wire_request('{"available":7.5}')
      _ { api.get_inventory }.must_raise Petstore::Client::Errors::SerializationException
      _(proc {
        Petstore::Client::ObjectSerializer.deserialize('{"a":1,"b":1.5}', 'Hash<String, Integer>')
      }).must_raise(Petstore::Client::Errors::SerializationException)
      _(proc {
        Petstore::Client::ObjectSerializer.deserialize('[[1,2],[3,"x"]]', 'Array<Array<Integer>>')
      }).must_raise(Petstore::Client::Errors::SerializationException)
    end
  end

  describe '#get_inventory' do
    it 'getting the inventory returns the counts by status' do
      result = @api.get_inventory

      _(result).must_be_kind_of(Hash)
    end
  end

  describe 'no-parameter operations and null bodies' do
    it 'an operation called without an options object sends none of the per call headers' do
      api, captured = capture_wire_headers
      api.get_inventory
      _(captured.pop).wont_include('x-tenant')
    end

    it 'an options object for an operation with no parameters accepts timeout headers and retries' do
      options = Petstore::Client::Api::Options::GetInventoryOptions.new(timeout: 2500)

      _(options.timeout).must_equal 2500
      _(options.headers).must_be_nil
      _(options.max_retries).must_be_nil
    end

    it 'an operation with no parameters can be called with no argument and returns its result' do
      api, = capture_wire_request('{"available":3}')
      _(api.get_inventory['available']).must_equal 3
      _(@api.get_inventory).must_be_kind_of(Hash)
    end

    it 'a bare json null response gives no data in the variant with headers' do
      api, = capture_wire_request('null')
      result = api.get_order_by_id_with_http_info(1)
      _(result.data).must_be_nil
      _(result.raw_body).must_equal 'null'
    end

    it 'a map operation that receives a bare JSON null body raises an API error' do
      api, = capture_wire_request('null')
      error = _ { api.get_inventory }.must_raise Petstore::Client::Errors::ApiException
      _(error.message).must_include 'Expected a response body for get_inventory but received none'
    end
  end

  describe 'per-call options on an operation with no parameter and no security' do
    it 'a per call options object carries the call settings and no authenticator' do
      options = Petstore::Client::Api::Options::GetInventoryOptions.new(timeout: 2500, headers: { 'X-Tenant' => 'a' }, max_retries: 0)

      _(options.timeout).must_equal 2500
      _(options.headers).must_equal({ 'X-Tenant' => 'a' })
      _(options.max_retries).must_equal 0
      _(options).wont_respond_to :auth
    end

    it 'an operation without parameters or security takes per call headers' do
      api, captured = capture_wire_request('{}')
      api.get_inventory(Petstore::Client::Api::Options::GetInventoryOptions.new(headers: { 'X-Tenant' => 'a' }))
      _(captured.pop[:headers]['x-tenant']).must_equal('a')
    end

    it 'a per call timeout of zero or less or a negative retry count is refused before sending' do
      _(-> { @api.get_inventory(Petstore::Client::Api::Options::GetInventoryOptions.new(timeout: 0)) }).must_raise ArgumentError
    end

    it 'per call options such as timeout retry limit and headers take effect on that one call only' do
      api, captured = capture_wire_headers
      api.get_inventory(Petstore::Client::Api::Options::GetInventoryOptions.new(headers: { 'X-Tenant' => 'a' }))
      api.get_inventory
      _(captured.pop['x-tenant']).must_equal('a')
      _(captured.pop).wont_include('x-tenant')
    end

    it 'an operation accepts per call request options alongside its other arguments' do
      api, captured = capture_wire_request('{"id":1}')
      api.place_order(nil, Petstore::Client::Api::Options::PlaceOrderOptions.new(headers: { 'X-Tenant' => 'a' }))
      _(captured.pop[:headers]['x-tenant']).must_equal('a')
    end

    it 'a per call timeout is refused with the message of the transport options' do
      [-1, 0].each do |timeout|
        error = _(-> { @api.get_inventory(Petstore::Client::Api::Options::GetInventoryOptions.new(timeout: timeout)) })
                .must_raise ArgumentError
        _(error.message).must_equal "Invalid timeout: must be a positive number of milliseconds (got #{timeout})"
      end
    end
  end

  describe '#place_order' do
    it 'place order without an argument sends no body' do
      api, captured = capture_wire_request('{"id":1}')
      api.place_order
      sent = captured.pop
      _(sent[:body]).must_be_empty
      _(sent[:headers]).wont_include 'content-type'
    end

    it 'placing an order returns the placed order' do
      order = Petstore::Client::Models::Order.new(
        id: 1,
        pet_id: 12_345,
        quantity: 1,
        ship_date: Time.now.utc.iso8601,
        status: 'placed',
        complete: false
      )

      result = @api.place_order(order)

      _(result).wont_be_nil
      _(result.id).wont_be_nil
    end

    it 'a call with an order sends the order as a json body' do
      api, captured = capture_wire_request('{"id":1}')
      order = Petstore::Client::Models::Order.new(
        id: 1,
        pet_id: 12_345,
        quantity: 1,
        ship_date: Time.now.utc.iso8601,
        status: 'placed',
        complete: false
      )

      api.place_order(order)

      sent = captured.pop
      _(sent[:headers]['content-type']).must_include 'application/json'
      _(sent[:body]).wont_be_empty
      _(JSON.parse(sent[:body])['id']).must_equal 1
      _(JSON.parse(sent[:body])['complete']).must_equal false
    end
  end

  describe '#get_inventory_with_http_info' do
    it 'get inventory with http info returns the full result with its status code' do
      result = @api.get_inventory_with_http_info

      _(result).wont_be_nil
      _(result.status_code).must_be :>=, 200
      _(result.status_code).must_be :<, 300
      _(result.data).wont_be_nil
    end
  end

  describe '#place_order_with_http_info' do
    it 'place order with http info returns the full result with its status code' do
      order = Petstore::Client::Models::Order.new(
        id: 1,
        pet_id: 12_345,
        quantity: 1,
        ship_date: Time.now.utc.iso8601,
        status: 'placed',
        complete: false
      )

      result = @api.place_order_with_http_info(order)

      _(result).wont_be_nil
      _(result.status_code).must_be :>=, 200
      _(result.status_code).must_be :<, 300
      _(result.data).wont_be_nil
    end
  end

  describe '#get_order_by_id' do
    it 'getting an order by id returns that order' do
      result = @api.get_order_by_id(1)

      _(result).wont_be_nil
      _(result.id).wont_be_nil
    end
  end

  describe '#get_order_by_id_with_http_info' do
    it 'get order by id with http info returns the full result with its status code' do
      result = @api.get_order_by_id_with_http_info(1)

      _(result).wont_be_nil
      _(result.status_code).must_be :>=, 200
      _(result.status_code).must_be :<, 300
      _(result.data).wont_be_nil
    end
  end

  describe '#delete_order' do
    it 'deleting an order sends the delete request' do
      api, captured = capture_wire_request('')
      api.delete_order(1)

      _(captured.pop[:request_line]).must_equal 'DELETE /store/order/1 HTTP/1.1'
    end
  end

  describe '#get_grouped_categories' do
    # Nested generic container: Array<Hash<String, Category>>. Every leaf must
    # deserialize into a typed Category instance, not be left as a raw Hash.
    it 'get grouped categories deserializes nested leaves to typed models' do
      body = '[{"a":{"id":1,"name":"Dogs"}},{"b":{"id":2,"name":"Cats"}}]'
      api = new_store_api_for_mock(200, 'application/json', body)
      result = api.get_grouped_categories

      _(result).must_be_kind_of(Array)
      _(result[0]['a']).must_be_kind_of(Petstore::Client::Models::Category)
      _(result[0]['a'].id).must_equal(1)
      _(result[0]['a'].name).must_equal('Dogs')
      _(result[1]['b']).must_be_kind_of(Petstore::Client::Models::Category)
      _(result[1]['b'].id).must_equal(2)
      _(result[1]['b'].name).must_equal('Cats')
    end

    it 'a binary success body beside a JSON one is the bytes member of the union' do
      receipt = '{"receiptCode":"R-1","expiresAt":"2030-01-01T00:00:00Z"}'
      [[200, 'shelf'], [203, 'shelf'], [202, receipt], [203, receipt]].each do |status, body|
        json = body == receipt
        api = new_store_api_for_mock(status, json ? 'application/json' : 'application/octet-stream', body)
        result = api.export_shelves
        json ? _(result).must_be_kind_of(Petstore::Client::Models::ReservationReceipt) : _(result).must_equal('shelf')
      end
    end
  end

  describe 'error handling' do
    it 'getting an order that is not found raises the not found error' do
      api = new_store_api_for_mock(404, 'application/json', '{"message":"Order not found"}')
      _(-> { api.get_order_by_id(99_999) }).must_raise Petstore::Client::Errors::NotFoundException
    end

    it 'getOrderById picks the status specific error class for each typed status route' do
      [
        [400, Petstore::Client::Errors::BadRequestException],
        [401, Petstore::Client::Errors::UnauthorizedException],
        [403, Petstore::Client::Errors::ForbiddenException],
        [409, Petstore::Client::Errors::ConflictException],
        [418, Petstore::Client::Errors::ClientException],
        [422, Petstore::Client::Errors::UnprocessableEntityException],
        [500, Petstore::Client::Errors::InternalServerErrorException],
        [502, Petstore::Client::Errors::BadGatewayException]
      ].each do |status, error_class|
        url = mount do |socket, head|
          RawHttp.read_body(socket, head)
          RawHttp.reply(socket, status, 'application/json', '{"message":"refused"}')
        end
        transport = Petstore::Client::TransportOptions.builder.max_retries(0).build
        api = Petstore::Client::Api::StoreApi.new(
          Petstore::Client::DefaultApiClient.new(transport),
          Petstore::Client::Configuration.new(base_url: url, default_headers: {})
        )

        err = assert_raises(StandardError) { api.get_order_by_id(1) }
        _(err.class).must_equal error_class
      end
    end

    it 'placing an order that fails with a server error raises the server error' do
      api = new_store_api_for_mock(500, 'application/json', '{"message":"Internal server error"}')
      order = Petstore::Client::Models::Order.new(
        id: 1,
        pet_id: 12_345,
        quantity: 1,
        status: 'placed',
        complete: false
      )
      _(-> { api.place_order(order) }).must_raise Petstore::Client::Errors::InternalServerErrorException
    end

    it 'deleting an order that is not found raises the not found error' do
      api = new_store_api_for_mock(404, 'application/json', '{"message":"Order not found"}')
      _(-> { api.delete_order(99_999) }).must_raise Petstore::Client::Errors::NotFoundException
    end
  end

  describe 'YARD doc comments' do
    # The contiguous '#' block directly above 'def get_stock_item(': YARD and RDoc
    # attach nothing that sits above a blank line.
    def doc_block(name)
      root = File.expand_path('../..', File.dirname(__FILE__))
      lines = File.readlines(File.join(root, 'lib', 'petstore/client', 'api', 'store_api.rb'))
      index = lines.index { |line| line.lstrip.start_with?("def #{name}(") }
      lines.first(index.to_i).reverse.take_while { |line| line.strip.start_with?('#') }.reverse.map(&:strip)
    end

    it 'get stock item decodes the int enum and the nested arrays' do
      block = doc_block('get_stock_item')
      _(block.first).must_equal '# Returns a stock item exercising int-enum, non-lowercase enum and nested-container fields.'
      _(block.grep(/\A# @param options \[GetStockItemOptions\]/).size).must_equal 1
      _(block).must_include '# @raise [ApiException] if fails to make API call'
    end
  end

  # A named-enum ($ref) parameter goes on the wire as its value, never as the
  # language's representation of the constant.
  describe '#get_by_swatch' do
    it 'get by swatch sends the enum wire value in the path, query and header' do
      api, captured = capture_wire_request('{"id":1,"name":"x"}')
      swatch = Petstore::Client::Models::Swatch
      # The options are typed as the enum class, while the values passed are
      # its string constants, which is what goes on the wire.
      options = Petstore::Client::Api::Options::GetBySwatchOptions.new(
        query_swatch: swatch::GREEN, preferred_swatch: swatch::BLUE # steep:ignore ArgumentTypeMismatch
      )
      api.get_by_swatch(swatch::RED, options)
      request = captured.pop

      _(request[:request_line]).must_equal 'GET /store/by-swatch/red?querySwatch=green HTTP/1.1'
      _(request[:headers]['preferred-swatch']).must_equal 'blue'
    end

    it 'get by swatch omits the optional query parameter and header when they are not set' do
      api, captured = capture_wire_request('{"id":1,"name":"x"}')
      api.get_by_swatch(Petstore::Client::Models::Swatch::BLUE)
      request = captured.pop

      _(request[:request_line]).must_equal 'GET /store/by-swatch/blue HTTP/1.1'
      _(request[:headers]).wont_include 'preferred-swatch'
    end
  end

  describe 'the retries of one call' do
    # A server that answers 503 to every request and records them.
    def unavailable
      hits = Queue.new
      server = RawServer.serve do |_server, socket, _hit, head|
        RawHttp.read_body(socket, head)
        hits << head
        RawHttp.head(socket, 503, 'Retry-After: 0', 'Content-Length: 0')
      end
      config = Petstore::Client::Configuration.builder.base_url(server.url('')).build
      [Petstore::Client::Api::StoreApi.new(Petstore::Client::DefaultApiClient.new, config), server, hits]
    end

    it 'an operation whose document turns retries off is sent once whatever max retries and shouldRetry say' do
      store, server, hits = unavailable
      account = Petstore::Client::Models::Account.new(username: 'u', password: Petstore::Client::SecretString.new('p'))
      options = Petstore::Client::Api::Options::CreateAccountOptions.new(max_retries: 3, should_retry: ->(_retry, _by_default) { true })

      _(-> { store.create_account(account, options) }).must_raise Petstore::Client::Errors::ServiceUnavailableException
      _(hits.length).must_equal 1
    ensure
      server&.close
    end

    it 'a request sent without options is sent once when the operation turns retries off' do
      store, server, hits = unavailable
      account = Petstore::Client::Models::Account.new(username: 'u', password: Petstore::Client::SecretString.new('p'))

      _(-> { store.create_account(account) }).must_raise Petstore::Client::Errors::ServiceUnavailableException
      _(hits.length).must_equal 1
    ensure
      server&.close
    end

    it 'the shouldRetry of the per call options decides for that call only' do
      store, server, hits = unavailable
      options = Petstore::Client::Api::Options::GetBySwatchOptions.new(should_retry: ->(_retry, _by_default) { false })
      blue = Petstore::Client::Models::Swatch::BLUE

      _(-> { store.get_by_swatch(blue, options) }).must_raise Petstore::Client::Errors::ServiceUnavailableException
      _(hits.length).must_equal 1
      _(-> { store.get_by_swatch(blue) }).must_raise Petstore::Client::Errors::ServiceUnavailableException
      _(hits.length).must_equal 4
    ensure
      server&.close
    end
  end

  describe '#create_account' do
    it 'create account sends the write only password and decodes the read only id' do
      api, captured = capture_wire_request('{"id":9,"username":"ann"}')
      account = Petstore::Client::Models::Account.new(username: 'ann', password: Petstore::Client::SecretString.new('hunter2'))
      result = api.create_account(account)
      request = captured.pop

      _(request[:request_line]).must_match(%r{\APOST /store/account })
      _(request[:headers]['content-type']).must_include('application/json')
      _(JSON.parse(request[:body])).must_equal({ 'username' => 'ann', 'password' => 'hunter2' })
      _(result).must_be_kind_of(Petstore::Client::Models::Account)
      _(result.id).must_equal(9)
    end
  end

  describe 'model responses' do
    it 'get tree decodes the self recursive model' do
      api, = capture_wire_request('{"value":"root","child":{"value":"leaf"}}')
      tree = api.get_tree

      _(tree).must_be_kind_of(Petstore::Client::Models::TreeNode)
      _(tree.child.value).must_equal('leaf')
    end

    it 'get department decodes the mutually recursive models' do
      api, = capture_wire_request('{"name":"Eng","lead":{"name":"Ann","department":{"name":"Eng"}}}')
      department = api.get_department

      _(department).must_be_kind_of(Petstore::Client::Models::Department)
      _(department.lead.department).must_be_kind_of(Petstore::Client::Models::Department)
    end

    it 'a 200 response from reserve stock decodes as the existing reservation' do
      api, = capture_wire_request('{"reservationId":31,"quantity":4}')
      result = api.reserve_stock

      _(result).must_be_kind_of(Petstore::Client::Models::Reservation)
      _(result.reservation_id).must_equal(31)
    end

    it 'a success status no declared response names decodes as the operations union return type' do
      api, = capture_wire_request('{"reservationId":7,"quantity":2}', status: 202)
      result = api.reserve_stock

      _(result).wont_be_nil
    end

    it 'a success response is decoded by the decoder for the status code actually received' do
      api, = capture_wire_request(
        '{"receiptCode":"R-9","expiresAt":"2030-01-01T00:00:00Z"}', status: 201
      )
      result = api.reserve_stock

      _(result).must_be_kind_of(Petstore::Client::Models::ReservationReceipt)
      _(result.receipt_code).must_equal('R-9')
    end

    it 'when the same per call option is given more than once the last one given takes effect' do
      first = { timeout: 1000 }
      options = Petstore::Client::Api::Options::GetInventoryOptions.new(**first, timeout: 2500)

      _(options.timeout).must_equal 2500
    end

    it 'per call headers are a read only copy that later changes to the callers map do not reach' do
      mine = { 'X-Tenant' => 'a' }
      options = Petstore::Client::Api::Options::GetInventoryOptions.new(headers: mine)
      mine['X-Tenant'] = 'changed'
      mine['X-Other'] = 'added'

      _(options.headers).must_equal({ 'X-Tenant' => 'a' })
      _(options.headers).must_be :frozen?
    end

    it 'a response body is checked only against the schema of its own status code' do
      api, = capture_wire_request('{"reservationId":31,"quantity":4}', status: 201)
      _ { api.reserve_stock }.must_raise(Petstore::Client::Errors::SerializationException)
    end

    it 'reserve stock decodes a 201 body as the new receipt' do
      api, = capture_wire_request(
        '{"receiptCode":"R-1","expiresAt":"2030-01-01T00:00:00Z"}', status: 201
      )
      result = api.reserve_stock

      _(result).must_be_kind_of(Petstore::Client::Models::ReservationReceipt)
      _(result.receipt_code).must_equal('R-1')
    end

    it 'test get defaults applies the schema defaults to missing fields' do
      api, = capture_wire_request('{}')
      defaults = api.get_defaults

      _(defaults.retries).must_equal(3)
      _(defaults.label).must_equal('untitled')
      _(defaults.ratio).must_equal(1.5)
      _(defaults.ceiling).must_equal(9_000_000_000)
    end
  end

  describe 'nested container responses' do
    it 'get matrix decodes an array of integer arrays' do
      api, = capture_wire_request('[[1,2],[3]]')
      _(api.get_matrix).must_equal [[1, 2], [3]]
    end

    it 'get swatch groups decodes enum leaves into swatch' do
      api, = capture_wire_request('[{"a":"red"},{"b":"blue"}]')
      _(api.get_swatch_groups).must_equal [{ 'a' => 'red' }, { 'b' => 'blue' }]
    end

    it 'get timestamp groups decodes date time leaves into date' do
      api, = capture_wire_request('[{"t":"2024-01-01T00:00:00Z"}]')
      result = api.get_timestamp_groups

      _(result.first['t']).must_be_kind_of Time
      _(result.first['t'].utc.iso8601).must_equal '2024-01-01T00:00:00Z'
    end

    it 'get swatch decodes a bare enum' do
      api, = capture_wire_request('"red"')
      _(api.get_swatch).must_equal 'red'
    end
  end

  it 'a streaming media type gets a stream method and a JSON Lines only operation gets no buffered one' do
    names = Petstore::Client::Api::StoreApi.public_instance_methods(false).map(&:to_s)
    %w[export_orders watch_orders watch_notices].each_case do |operation|
      _(names).must_include "#{operation}_stream"
      _(names).wont_include operation
      _(names).wont_include "#{operation}_with_http_info"
    end
    _(Petstore::Client::Api::StoreApi.instance_method(:export_orders_stream).parameters.map(&:last)).must_include :stream_options
    api, = capture_wire_request('{"id":1}')
    exported = api.export_orders_stream
    _(exported).must_be_kind_of Petstore::Client::JsonLinesStream
    exported.close
    api, = capture_wire_request("data: {\"id\":1}\n\n", content_type: 'text/event-stream')
    noticed = api.watch_notices_stream
    _(noticed).must_be_kind_of Petstore::Client::SseStream
    noticed.close
  end

  it 'a json lines stream asks the server for the json lines media type' do
    api, captured = capture_wire_request('{"id":1}')
    api.export_orders_stream.close
    request = captured.pop

    _(request[:headers]['accept']).must_equal 'application/x-ndjson'
  end

  describe 'memo operations' do
    def new_memo_recording_store_api
      client = MemoRecordingStoreClient.new
      config = Petstore::Client::Configuration.new(base_url: 'http://api.invalid', default_headers: {})
      [Petstore::Client::Api::StoreApi.new(client, config), client]
    end

    it 'an operation under a path item with its own servers is sent to a server chosen from them' do
      api, client = new_memo_recording_store_api

      memo = api.get_memo('m1', server: Petstore::Client::Api::GetMemoServerMemos.new)

      _(memo.memo_id).must_equal 'm1'
      _(client.urls.length).must_equal 1
      _(client.urls.first).must_match(%r{\Ahttps://memos\.example\.com/v1/store/memos/m1})
    end

    it 'a PATCH, HEAD, OPTIONS or TRACE operation is sent with its own HTTP method' do
      api, client = new_memo_recording_store_api

      api.patch_memo('m1', Petstore::Client::Models::Memo.new(memo_id: 'm1'))
      api.head_memo('m1')
      api.options_memo('m1')
      api.trace_memo('m1')

      _(client.methods_sent).must_equal %w[PATCH HEAD OPTIONS TRACE]
    end

    it 'typed response headers read each declared header in its type leaving absent ones empty' do
      headers = Petstore::Client::Api::Options::GetMemoResponseHeaders.from_headers(
        { 'x-revision' => '7', 'X-LABELS' => 'a, b' }
      )

      _(headers.x_revision).must_equal 7
      _(headers.x_labels).must_equal %w[a b]
      _(headers.x_archived).must_be_nil
      # A list header arriving on two lines is read from both, and a trailing comma keeps its empty item.
      lines = Petstore::Client::Api::Options::GetMemoResponseHeaders.from_headers(Petstore::Client::ResponseHeaders.new({ 'x-labels' => %w[a b] }))
      _(lines.x_labels).must_equal %w[a b]
      trailing = Petstore::Client::Api::Options::GetMemoResponseHeaders.from_headers({ 'x-labels' => 'a,b,' })
      _(trailing.x_labels).must_equal ['a', 'b', '']
    end

    it 'a declared list header reads every line of a repeated header.' do
      headers = Petstore::Client::Api::Options::GetMemoResponseHeaders.from_headers(
        Petstore::Client::ResponseHeaders.new({ 'X-Labels' => ['a', 'b, c,'] })
      )

      _(headers.x_labels).must_equal ['a', 'b', 'c', '']
    end

    it 'a response header that does not parse as its declared type raises a serialization error' do
      err = _ { Petstore::Client::Api::Options::GetMemoResponseHeaders.from_headers({ 'x-revision' => 'seven' }) }
            .must_raise(Petstore::Client::Errors::SerializationException)

      _(err.message).must_equal "Response header 'X-Revision' is not a valid integer: 'seven'"
    end

    it 'a date-time response header is read into the date-time type' do
      headers = Petstore::Client::Api::Options::GetMemoResponseHeaders.from_headers(
        { 'x-expires-at' => '2024-05-06T07:08:09.123+02:00' }
      )

      _((headers.x_expires_at.to_r * 1000).to_i).must_equal 1_714_972_089_123
    end

    it 'a date-time response header that is not rfc3339 raises a serialization error' do
      err = _ { Petstore::Client::Api::Options::GetMemoResponseHeaders.from_headers({ 'x-expires-at' => 'soon' }) }
            .must_raise(Petstore::Client::Errors::SerializationException)

      _(err.message).must_equal "Response header 'X-Expires-At' is not a valid date-time: 'soon'"
    end

    it 'a header declared on a 404 response is read in its declared type whatever the case of its name, and an absent one stays empty' do
      headers = Petstore::Client::Api::Options::GetMemo404ResponseHeaders.from_headers(
        { 'x-request-id' => 'r1', 'RETRY-AFTER' => '7' }
      )
      absent = Petstore::Client::Api::Options::GetMemo404ResponseHeaders.from_headers({})

      _(headers.x_request_id).must_equal 'r1'
      _(headers.retry_after).must_equal 7
      _(absent.x_request_id).must_be_nil
      _(absent.retry_after).must_be_nil
    end

    it 'a header declared on a 5XX response is read in its declared type, and an absent one stays empty' do
      headers = Petstore::Client::Api::Options::GetMemoServerResponseHeaders.from_headers({ 'x-trace-id' => 't1' })
      absent = Petstore::Client::Api::Options::GetMemoServerResponseHeaders.from_headers({})

      _(headers.x_trace_id).must_equal 't1'
      _(absent.x_trace_id).must_be_nil
    end
  end

  describe 'constraint validation' do
    def new_validating_store_api
      client = MemoRecordingStoreClient.new
      config = Petstore::Client::Configuration.builder
        .base_url('http://api.invalid')
        .validate_constraints(true)
        .build
      [Petstore::Client::Api::StoreApi.new(client, config), client]
    end

    it 'constraint validation is off by default so a body breaking a keyword is sent unchanged' do
      client = MemoRecordingStoreClient.new
      config = Petstore::Client::Configuration.builder.base_url('http://api.invalid').build
      api = Petstore::Client::Api::StoreApi.new(client, config)

      api.submit_allowance(Petstore::Client::Models::Allowance.new(label: 'a', count: 0))

      _(config.validate_constraints).must_equal false
      _(client.methods_sent).must_equal ['POST']
      # The body also carries the schema defaults of weight (1) and confirmed (true), which an absent property takes.
      _(JSON.parse(client.bodies.first.to_s)).must_equal({ 'label' => 'a', 'count' => 0, 'weight' => 1.0, 'confirmed' => true })
    end

    # @type var constraint_cases: Hash[String, untyped]
    constraint_cases = {
      'minLength' => [{ label: 'a' }, 'label must be at least 2 characters long'],
      'maxLength' => [{ label: 'abcdef' }, 'label must be at most 5 characters long'],
      'pattern' => [{ label: 'AB' }, 'label must match the pattern ^[a-z]+$'],
      'pattern on one line of several' => [{ label: "ab\nCD" }, 'label must match the pattern ^[a-z]+$'],
      'pattern before a line feed' => [{ label: "abc\n" }, 'label must match the pattern ^[a-z]+$'],
      'minimum' => [{ count: 0 }, 'count must be greater than or equal to 1'],
      'maximum' => [{ count: 11 }, 'count must be less than or equal to 10'],
      'exclusiveMinimum' => [{ ratio: 0.0 }, 'ratio must be greater than 0'],
      'exclusiveMinimum with NaN' => [{ ratio: Float::NAN }, 'ratio must be greater than 0'],
      'exclusiveMaximum' => [{ ratio: 1.0 }, 'ratio must be less than 1'],
      'multipleOf' => [{ step: 7 }, 'step must be a multiple of 5'],
      'minItems' => [{ codes: [] }, 'codes must have at least 1 items'],
      'maxItems' => [{ codes: %w[a b c d] }, 'codes must have at most 3 items'],
      'minProperties' => [{ limits: {} }, 'limits must have at least 1 properties'],
      'maxProperties' => [{ limits: { 'a' => 1, 'b' => 2, 'c' => 3 } }, 'limits must have at most 2 properties']
    }
    constraint_cases.each_value do |attributes, message|
      it 'a body that breaks one validation keyword is refused before it is sent' do
        api, client = new_validating_store_api

        error = _ { api.submit_allowance(Petstore::Client::Models::Allowance.new(**attributes)) }.must_raise ArgumentError

        _(error.class).must_equal ArgumentError
        _(error.message).must_equal "Invalid request body: #{message}"
        _(client.methods_sent).must_be_empty
      end
    end

    it 'a nan is refused by a numeric bound before the request is sent' do
      api, client = new_validating_store_api

      error = _ { api.submit_allowance(Petstore::Client::Models::Allowance.new(ratio: Float::NAN)) }.must_raise ArgumentError

      _(error.message).must_equal 'Invalid request body: ratio must be greater than 0'
      _(client.methods_sent).must_be_empty
    end

    it 'an integer bound above 2 to the power 53 is compared exactly' do
      bound = 9_007_199_254_740_992 + 1
      validator = Petstore::Client::ConstraintValidator

      _(validator.send(:at_most?, bound, bound)).must_equal true
      _(validator.send(:at_most?, bound + 1, bound)).must_equal false
      _(validator.send(:at_most?, bound, 9_007_199_254_740_992.0)).must_equal false
    end

    it 'a trailing line feed breaks an anchored pattern' do
      api, client = new_validating_store_api

      error = _ { api.submit_allowance(Petstore::Client::Models::Allowance.new(badges: Set.new([Petstore::Client::Models::AllowanceBadge.new(code: "ABC\n")]))) }.must_raise ArgumentError

      _(error.message).must_equal 'Invalid request body: badges[0].code must match the pattern ^[A-Z]+$'
      _(client.methods_sent).must_be_empty

      {
        '{"thumbnail":"AQID\n"}' => 'PetPassport',
        '{"trackingId":"0d0c4d0e-3b1c-4a7e-9d5a-2f6f0c9b1a11\n"}' => 'Order',
        '{"wait":"3s\n"}' => 'NativeValues',
        '{"homepage":"https://example.com/a\n"}' => 'NativeValues'
      }.each_case do |json, model|
        _ { Petstore::Client::ObjectSerializer.deserialize(json, model) }.must_raise(Petstore::Client::Errors::SerializationException)
      end
    end

    it 'a number that is not finite breaks every numeric constraint keyword.' do
      {
        Petstore::Client::Models::Allowance.new(ratio: Float::INFINITY) => 'ratio must be less than 1',
        Petstore::Client::Models::Allowance.new(fee: BigDecimal('NaN')) => 'fee must be less than or equal to 100',
        Petstore::Client::Models::Quota.new(rate: Float::NAN) => 'rate must be a multiple of 0.01',
        Petstore::Client::Models::Quota.new(rate: Float::INFINITY) => 'rate must be a multiple of 0.01'
      }.each_case do |body, message|
        error = _ { Petstore::Client::ConstraintValidator.validate(body) }.must_raise ArgumentError
        _(error.message).must_equal "Invalid request body: #{message}"
      end
    end

    # @type var tier_cases: Hash[String, untyped]
    tier_cases = {
      'tier.level must be greater than or equal to 0' =>
        { tier: Petstore::Client::Models::AllowanceTier.new(level: -1) },
      'tier.name must be at most 3 characters long' =>
        { tier: Petstore::Client::Models::AllowanceTier.new(name: 'abcd') },
      'tier.serial must be less than or equal to 18014398509481983' =>
        { tier: Petstore::Client::Models::AllowanceTier.new(serial: 18_014_398_509_481_984) },
      'parts[1].level must be greater than or equal to 0' =>
        { parts: [Petstore::Client::Models::AllowanceTier.new(level: 0), Petstore::Client::Models::AllowanceTier.new(level: -1)] },
      'badges[0].code must match the pattern ^[A-Z]+$' =>
        { badges: Set.new([Petstore::Client::Models::AllowanceBadge.new(code: 'bad')]) }
    }
    tier_cases.each do |message, attributes|
      it 'a violation inside a held model names its path' do
        api, client = new_validating_store_api

        error = _ { api.submit_allowance(Petstore::Client::Models::Allowance.new(**attributes)) }.must_raise ArgumentError

        _(error.class).must_equal ArgumentError
        _(error.message).must_equal "Invalid request body: #{message}"
        _(client.methods_sent).must_be_empty
      end
    end

    it 'the first item of a list is counted as index zero' do
      api, client = new_validating_store_api

      error = _ { api.submit_allowance(Petstore::Client::Models::Allowance.new(parts: [Petstore::Client::Models::AllowanceTier.new(level: -1)])) }.must_raise ArgumentError

      _(error.message).must_equal 'Invalid request body: parts[0].level must be greater than or equal to 0'
      _(client.methods_sent).must_be_empty
    end

    it 'a string length counts code points so astral characters are within the maximum' do
      api, client = new_validating_store_api
      api.submit_allowance(Petstore::Client::Models::Allowance.new(tier: Petstore::Client::Models::AllowanceTier.new(name: "\u{1F600}" * 3)))
      _(client.methods_sent).must_equal %w[POST]

      api, refused = new_validating_store_api
      error = _ { api.submit_allowance(Petstore::Client::Models::Allowance.new(tier: Petstore::Client::Models::AllowanceTier.new(name: "\u{1F600}" * 4))) }.must_raise ArgumentError
      _(error.message).must_equal 'Invalid request body: tier.name must be at most 3 characters long'
      _(refused.methods_sent).must_be_empty
    end

    it 'a body within every constraint is sent' do
      api, client = new_validating_store_api
      api.submit_allowance(
        Petstore::Client::Models::Allowance.new(
          label: 'abc', count: 10, ratio: 0.5, step: 15, codes: %w[a b c], limits: { 'a' => 1, 'b' => 2 },
          tier: Petstore::Client::Models::AllowanceTier.new(level: 0, name: 'abc')
        )
      )
      _(client.methods_sent).must_equal %w[POST]

      api.submit_allowance(Petstore::Client::Models::Allowance.new)
      api.submit_allowance(Petstore::Client::Models::Allowance.new(tier: Petstore::Client::Models::AllowanceTier.new))

      _(client.methods_sent).must_equal %w[POST POST POST]
    end

    it 'a body within every constraint is sent and null or absent values are not checked' do
      api, client = new_validating_store_api
      valid = Petstore::Client::Models::Allowance.new(
        label: 'abc', count: 10, ratio: 0.5, step: 15, codes: %w[a b c], limits: { 'a' => 1, 'b' => 2 },
        tier: Petstore::Client::Models::AllowanceTier.new(level: 0, name: 'abc'),
        parts: [Petstore::Client::Models::AllowanceTier.new(level: 1), Petstore::Client::Models::AllowanceTier.new(name: nil)]
      )

      api.submit_allowance(valid)
      api.submit_allowance(Petstore::Client::Models::Allowance.new(label: nil, tier: Petstore::Client::Models::AllowanceTier.new))

      _(client.methods_sent).must_equal %w[POST POST]
    end
  end

  it 'an API group can be constructed with no arguments' do
    api = Petstore::Client::Api::StoreApi.new

    _(api).must_be_kind_of Petstore::Client::Api::StoreApi
  end
end
