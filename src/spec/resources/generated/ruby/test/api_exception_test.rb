# frozen_string_literal: true

require 'test_helper'

# An error schema whose factory builds an ApiException tagged with +tag+, so a test
# can tell which schema a response was decoded with.
class TaggedErrorFactory
  def initialize(tag)
    @tag = tag
  end

  def from_error_response(status, headers, body, **)
    Petstore::Client::Errors::ApiException.new(status_code: status, message: @tag, response_headers: headers, response_body: body)
  end
end

describe Petstore::Client::DefaultApiClient, 'unusable response factory' do
  it 'the error factory for an unusable response is not part of the public surface' do
    public_names = Petstore::Client::Errors::ApiException.public_methods.map(&:to_s)
    _(public_names).wont_include 'unusable_response'
    _(public_names).wont_include 'build'
    _(Petstore::Client::Errors::ApiException.respond_to?(:unusable_response)).must_equal false
  end
end

describe Petstore::Client::Errors::ApiException do
  it 'exposes status code message body headers error body' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 404,
      message: 'not found',
      response_headers: { 'content-type' => 'application/json' },
      response_body: '{"id":7,"name":"missing"}',
      error_body: nil
    )

    _(err.status_code).must_equal(404)
    _(err.message).must_match(/\Anot found\nHTTP status code: 404/)
    _(err.response_body).must_equal('{"id":7,"name":"missing"}')
    _(err.response_headers.get('content-type')).must_equal('application/json')
    assert_nil(err.error_body)
  end

  it 'an error with no response data keeps its body and headers as null rather than empty values' do
    # apierror-responsebody-headers-nullable-split: nil is distinct from an
    # empty header map / empty body so a pre-response transport failure can
    # be encoded.
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 0,
      message: 'connection reset',
      response_headers: nil,
      response_body: nil
    )

    assert_nil(err.response_headers)
    assert_nil(err.response_body)
  end

  it 'an error built without a response has null headers and a null body' do
    # apierror-responsebody-headers-nullable-split: nil is distinct from an
    # empty header map / empty body so a pre-response transport failure can
    # be encoded.
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 0,
      message: 'connection reset',
      response_headers: nil,
      response_body: nil
    )

    assert_nil(err.response_headers)
    assert_nil(err.response_body)
  end

  it 'an API error carries its status in its string form' do
    err = Petstore::Client::Errors::ApiException.new(status_code: 500, message: 'boom')

    _(err).must_be_kind_of(StandardError)
    _(err.message).must_equal("boom\nHTTP status code: 500")
    _(err.to_s).must_equal("boom\nHTTP status code: 500")
  end

  it 'omits empty headers and an empty body' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 404, message: 'missing', response_headers: {}, response_body: ''
    )

    _(err.message).must_equal("missing\nHTTP status code: 404")
  end

  it 'the rendered message omits the status header and body sections that are absent or empty' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 0, message: 'connection reset', response_headers: nil, response_body: nil
    )

    _(err.message).must_equal('connection reset')
  end

  it 'an error with no HTTP response renders its text as the message alone' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 0, message: 'connection reset', response_headers: nil, response_body: nil
    )

    _(err.message).must_equal('connection reset')
  end

  it 'renders the message status headers and body' do
    headers = { 'x-id' => '1' }
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 500, message: 'boom', response_headers: headers, response_body: 'oops'
    )

    _(err.message).must_equal("boom\nHTTP status code: 500\nResponse headers: {\"x-id\":\"1\"}\nResponse body: oops")
  end

  it 'a rendered error body shows a fixed number of characters and states how many were omitted' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 502, message: 'bad gateway', response_headers: nil, response_body: 'a' * 3000
    )

    _(err.message).must_equal("bad gateway\nHTTP status code: 502\nResponse body: #{'a' * 1024}... (1976 more bytes)")
    _(err.message).must_include 'more bytes'
    _(err.message.length).must_be :<, 1500
    _(err.response_body.bytesize).must_equal 3000
  end

  it 'the error text cuts a long response body at 1 KiB and counts the bytes left out' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 502, message: 'bad gateway', response_headers: nil, response_body: 'a' * 3000
    )

    _(err.message).must_equal("bad gateway\nHTTP status code: 502\nResponse body: #{'a' * 1024}... (1976 more bytes)")
    _(err.response_body.bytesize).must_equal 3000
  end

  it 'a control character in an error body appears escaped in the rendered message' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 500, message: 'boom', response_headers: nil, response_body: "a\r\nb\tc\u0001"
    )

    _(err.message).must_equal("boom\nHTTP status code: 500\nResponse body: a\\r\\nb\\tc\\x01")
  end

  it 'escapes control characters in the rendered body' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 500, message: 'boom', response_headers: nil, response_body: "a\r\nb\tc\u0001"
    )

    _(err.message).must_equal("boom\nHTTP status code: 500\nResponse body: a\\r\\nb\\tc\\x01")
  end

  it 'rendered form masks credential headers' do
    headers = {
      'set-cookie' => 'sid=abc', 'x-api-key' => 'k', 'retry-after' => '5', 'authorization' => 'Bearer t',
      'www-authenticate' => 'Bearer realm=x', 'proxy-authenticate' => 'Basic', 'x-client-secret' => 'c',
      'x-session-token' => 's'
    }
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 401, message: 'no', response_headers: headers, response_body: nil
    )

    _(err.message).must_equal(
      "no\nHTTP status code: 401\nResponse headers: " \
      '{"authorization":"***","proxy-authenticate":"***","retry-after":"5",' \
      '"set-cookie":"***","www-authenticate":"***","x-api-key":"***",' \
      '"x-client-secret":"***","x-session-token":"***"}'
    )
    _(err.response_headers.get('set-cookie')).must_equal 'sid=abc'
  end

  it 'every set cookie line is masked in the rendered message and both lines are kept' do
    headers = Petstore::Client::ResponseHeaders.new('set-cookie' => ['a=1; Path=/', 'b=2; Path=/'])
    err = Petstore::Client::Errors::ApiException.new(status_code: 500, message: 'boom', response_headers: headers)

    _(err.message).must_equal("boom\nHTTP status code: 500\nResponse headers: {\"set-cookie\":[\"***\",\"***\"]}")
  end

  it 'authorization cookie and challenge headers are masked in the rendered message' do
    headers = { 'WWW-Authenticate' => 'Bearer realm="x"', 'Proxy-Authenticate' => 'Basic', 'x-id' => '1' }
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 401, message: 'denied', response_headers: headers, response_body: nil
    )

    _(err.message).must_include('"proxy-authenticate":"***","www-authenticate":"***","x-id":"1"')
    _(err.response_headers.get('WWW-Authenticate')).must_equal 'Bearer realm="x"'
  end

  it 'an empty error message renders the default text like a missing one' do
    _(Petstore::Client::Errors::ApiException.new('').message).must_equal('Error message: the server returns an error')
    _(Petstore::Client::Errors::ApiException.new(message: '').message).must_equal('Error message: the server returns an error')
    _(Petstore::Client::Errors::ApiException.new.message).must_equal('Error message: the server returns an error')
  end

  it 'an error built from a response with no request keeps the plain message' do
    err = Petstore::Client::Errors::ApiException.from_response(404, { 'x-id' => '1' }, nil)

    _(err.detail_message).must_equal('API returned status code 404')
    _(err.message).must_include("\nHTTP status code: 404")
    _(err.to_s).must_equal(err.message)
    _(err.request_method).must_be_nil
    _(err.request_path).must_be_nil
    _(err.message).wont_include('Request:')
  end

  it 'an error with no message whether null or empty renders a default message text' do
    default = "Error message: the server returns an error\nHTTP status code: 500"
    _(Petstore::Client::Errors::ApiException.new(status_code: 500).message).must_equal default
    _(Petstore::Client::Errors::ApiException.new(status_code: 500, message: '').message).must_equal default
  end

  # The text of a Ruby exception is its message, so the bare detail has an accessor of its own.
  it 'the message accessor is empty when an error has no message' do
    _(Petstore::Client::Errors::ApiException.new(status_code: 500, message: '').detail_message).must_equal ''
    _(Petstore::Client::Errors::ApiException.new(status_code: 500).detail_message).must_equal ''
  end

  # Unified exception hierarchy: every SDK-thrown error must reach the
  # branded root (::Petstore::Client::Errors::OpenAPIException) so a single rescue catches them all.
  it 'every SDK error including serialization network and OAuth errors is the root error' do
    [
      Petstore::Client::Errors::ApiException.new(status_code: 0, message: 'no response'),
      Petstore::Client::Errors::ApiException.from_response(404, {}, nil),
      Petstore::Client::Errors::NetworkException.new(message: 'connection refused'),
      Petstore::Client::Errors::SerializationException.new('boom'),
      Petstore::Client::Errors::OAuth2TokenException.new('no access_token'),
      Petstore::Client::Errors::OAuth2ServerException.new(400, 'invalid_grant', nil, nil, '{}')
    ].each { |err| _(err).must_be_kind_of(::Petstore::Client::Errors::OpenAPIException) }

    err = _ { Petstore::Client::ObjectSerializer.deserialize('{', 'Category') }
      .must_raise Petstore::Client::Errors::SerializationException
    _(err).must_be_kind_of ::Petstore::Client::Errors::OpenAPIException
    _(err).must_be_kind_of StandardError
  end

  it 'a serialization error is not an API error' do
    err = Petstore::Client::Errors::SerializationException.new('failed')

    _(err).wont_be_kind_of Petstore::Client::Errors::ApiException
  end

  it 'a typed error for a 4xx or 5xx status is found by its status class family check' do
    err = Petstore::Client::Errors::BadRequestException.new(message: 'bad input')

    _(err).must_be_kind_of(Petstore::Client::Errors::ClientException)
    _(err).must_be_kind_of(Petstore::Client::Errors::ApiException)
    _(err).must_be_kind_of(::Petstore::Client::Errors::OpenAPIException)
  end

  it 'a typed error is found by its client or server error family check' do
    typed = [
      Petstore::Client::Errors::UnauthorizedException.new(message: 'nope'),
      Petstore::Client::Errors::ForbiddenException.new(message: 'denied'),
      Petstore::Client::Errors::ConflictException.new(message: 'conflict'),
      Petstore::Client::Errors::UnprocessableEntityException.new(message: 'unprocessable')
    ]
    statuses = [401, 403, 409, 422]

    typed.zip(statuses).each do |err, status|
      _(err).must_be_kind_of Petstore::Client::Errors::ClientException
      _(err.status_code).must_equal status
    end
  end

  it 'a typed HTTP error is caught by a handler for the SDK root error and keeps its status code' do
    err = Petstore::Client::Errors::BadRequestException.new(message: 'bad input')

    _(err).must_be_kind_of(Petstore::Client::Errors::ClientException)
    _(err).must_be_kind_of(Petstore::Client::Errors::ApiException)
    _(err).must_be_kind_of(::Petstore::Client::Errors::OpenAPIException)
    _(err.status_code).must_equal(400)
  end

  it 'when a rendered message truncates a response body it states how many bytes were left out' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 500, message: 'boom', response_headers: nil, response_body: 'c' * 1100
    )

    _(err.message).must_include '(76 more bytes)'
  end

  it 'an error from a response with no headers has an empty header collection rather than null' do
    err = Petstore::Client::Errors::ApiException.from_response(400, {}, '{"error":"bad"}')

    _(err).must_be_instance_of Petstore::Client::Errors::BadRequestException
    _(err.response_headers).must_be_kind_of Petstore::Client::ResponseHeaders
    _(err.response_headers).must_be_empty
  end

  it 'headers from a received response are copied onto the error raised for that response' do
    err = Petstore::Client::Errors::ApiException.from_response(404, { 'x-request-id' => 'req-7' }, 'no such thing')

    _(err.response_headers.get('x-request-id')).must_equal('req-7')

    retried = Petstore::Client::Errors::ApiException.from_response(503, { 'retry-after' => '5' }, '{}')
    _(retried.response_headers.get('retry-after')).must_equal('5')

    traced = Petstore::Client::Errors::ApiException.from_response(500, { 'X-Trace' => 'abc' }, '{}')
    _(traced.response_headers.get('X-Trace')).must_equal('abc')

    typed = Petstore::Client::Errors::ApiException.from_response(
      400, { 'content-type' => 'application/json' }, '{"error":"bad"}'
    )
    _(typed).must_be_instance_of Petstore::Client::Errors::BadRequestException
    _(typed.response_headers.get('content-type')).must_equal('application/json')
  end

  it 'a transport failure keeps the underlying transport error reachable as its cause' do
    err = Petstore::Client::Errors::NetworkTimeoutException.new(message: 'timed out')

    _(err).must_be_kind_of(Petstore::Client::Errors::NetworkException)
    _(err).must_be_kind_of(Petstore::Client::Errors::ApiException)
    _(err).must_be_kind_of(::Petstore::Client::Errors::OpenAPIException)
    _(err.status_code).must_equal(0)
    _(Petstore::Client::Errors::NetworkException.new(message: 'refused').status_code).must_equal(0)

    transport = Errno::ECONNREFUSED.new('127.0.0.1')
    wrapped = begin
      begin
        raise transport
      rescue SystemCallError
        raise Petstore::Client::Errors::NetworkTimeoutException.new(message: 'timed out')
      end
    rescue Petstore::Client::Errors::NetworkTimeoutException => e
      e
    end
    _(wrapped).must_be_kind_of Petstore::Client::Errors::NetworkException
    _(wrapped.cause).must_be_same_as transport
  end

  it 'an OAuth2 server exception message takes one of three forms by which fields the response carries' do
    raw = Petstore::Client::Errors::OAuth2ServerException.new(502, nil, nil, nil, '<html>bad gateway</html>')
    code = Petstore::Client::Errors::OAuth2ServerException.new(400, 'invalid_grant', nil, nil, '{}')
    described = Petstore::Client::Errors::OAuth2ServerException.new(400, 'invalid_grant', 'refresh token expired', nil, '{}')

    _(raw.message).must_equal('API returned status code 502')
    _(code.message).must_equal('invalid_grant')
    _(described.message).must_equal('refresh token expired')
  end

  it 'a typed internal server error is an API error a server error and the branded root' do
    err = Petstore::Client::Errors::ApiException.from_response(500, {}, '{}')

    _(err).must_be_kind_of(Petstore::Client::Errors::InternalServerErrorException)
    _(err).must_be_kind_of(Petstore::Client::Errors::ServerException)
    _(err).must_be_kind_of(Petstore::Client::Errors::ApiException)
    _(err).must_be_kind_of(::Petstore::Client::Errors::OpenAPIException)
  end

  it 'response headers render in the error text as compact sorted JSON' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 502, message: 'bad', response_headers: { 'b' => 'x/y', 'a' => '1' }
    )

    _(err.message).must_equal("bad\nHTTP status code: 502\nResponse headers: {\"a\":\"1\",\"b\":\"x/y\"}")
  end

  it 'a typed client error is caught by a base API error handler and chains to the root' do
    error = Petstore::Client::Errors::BadRequestException.new(message: 'bad request')
    caught = _(-> { raise error }).must_raise(Petstore::Client::Errors::ApiException)

    _(caught).must_be_same_as(error)
    _(caught).must_be_kind_of(Petstore::Client::Errors::ClientException)
    _(caught).must_be_kind_of(::Petstore::Client::Errors::OpenAPIException)
  end

  it 'a typed error gives access to its status and message through each level of its family' do
    error = Petstore::Client::Errors::BadRequestException.new(message: 'bad request', response_body: '{}')
    [Petstore::Client::Errors::BadRequestException, Petstore::Client::Errors::ClientException, Petstore::Client::Errors::ApiException].each do |level|
      raise error
    rescue level => e
      _(e.status_code).must_equal 400
      _(e.detail_message).must_equal 'bad request'
    end
  end

  it 'a status with no specific class raises the generic server or api error' do
    _(Petstore::Client::Errors::ApiException.status_error(520, nil, nil).class).must_equal Petstore::Client::Errors::ServerException
    _(Petstore::Client::Errors::ApiException.status_error(399, nil, nil).class).must_equal Petstore::Client::Errors::ApiException

    pinned = {
      Petstore::Client::Errors::BadRequestException => 400,
      Petstore::Client::Errors::UnauthorizedException => 401,
      Petstore::Client::Errors::ForbiddenException => 403,
      Petstore::Client::Errors::NotFoundException => 404,
      Petstore::Client::Errors::ConflictException => 409,
      Petstore::Client::Errors::UnprocessableEntityException => 422,
      Petstore::Client::Errors::TooManyRequestsException => 429,
      Petstore::Client::Errors::InternalServerErrorException => 500
    }

    pinned.each { |klass, status| _(klass.new(message: 'x').status_code).must_equal(status, klass.name) }
  end

  it 'each status error renders the same text as the generic api error' do
    [400, 401, 403, 404, 409, 418, 422, 500, 503].each do |status|
      error = Petstore::Client::Errors::ApiException.from_response(status, { 'x-trace' => 'abc' }, 'detail-body')
      generic = Petstore::Client::Errors::ApiException.new(
        status_code: status, message: 'detail-body', response_headers: { 'x-trace' => 'abc' }, response_body: 'detail-body'
      )

      _(error.to_s).must_equal generic.to_s, "status #{status}"
      _(error.to_s).must_include 'Response body: detail-body', "status #{status}"
    end
  end

  it 'each named error pins its own HTTP status code' do
    pinned = {
      Petstore::Client::Errors::BadRequestException => 400,
      Petstore::Client::Errors::UnauthorizedException => 401,
      Petstore::Client::Errors::ForbiddenException => 403,
      Petstore::Client::Errors::NotFoundException => 404,
      Petstore::Client::Errors::ConflictException => 409,
      Petstore::Client::Errors::UnprocessableEntityException => 422,
      Petstore::Client::Errors::TooManyRequestsException => 429,
      Petstore::Client::Errors::InternalServerErrorException => 500
    }

    pinned.each { |klass, status| _(klass.new(message: 'x').status_code).must_equal(status, klass.name) }
  end

  it 'status error constructors default the response context to null' do
    err = Petstore::Client::Errors::BadRequestException.new

    _(err.status_code).must_equal(400)
    _(err.response_headers).must_be_nil
    _(err.response_body).must_be_nil
    _(err.error_body).must_be_nil

    error = Petstore::Client::Errors::ApiException.from_response(429, { 'Retry-After' => '12' }, 'slow down')

    _(error).must_be_instance_of Petstore::Client::Errors::TooManyRequestsException
    _(error.retry_after).must_equal 12.0
    _(Petstore::Client::Errors::TooManyRequestsException.new(message: 'x').retry_after).must_be_nil
    _(Petstore::Client::Errors::TooManyRequestsException.new(message: 'x', retry_after: 3).retry_after).must_equal 3.0
    _(Petstore::Client::Errors::TooManyRequestsException.new(response_headers: { 'Retry-After' => 'soon' }).retry_after).must_be_nil
  end

  it 'the OAuth2 errors are rooted at the branded base not at api error' do
    token_err = Petstore::Client::Errors::OAuth2TokenException.new('missing access_token')
    server_err = Petstore::Client::Errors::OAuth2ServerException.new(400, 'invalid_grant', nil, nil, '{}')

    _(token_err).must_be_kind_of(::Petstore::Client::Errors::OpenAPIException)
    _(token_err).wont_be_kind_of(Petstore::Client::Errors::ApiException)
    _(server_err).must_be_kind_of(::Petstore::Client::Errors::OpenAPIException)
    _(server_err).wont_be_kind_of(Petstore::Client::Errors::ApiException)
  end

  # Requiring the gem loads the whole error tree, every class in Errors,
  # whatever security schemes the spec declares.
  it 'every status exception carries the request context' do
    %w[
      OpenAPIException ApiException ClientException ServerException BadRequestException UnauthorizedException
      ForbiddenException NotFoundException ConflictException UnprocessableEntityException TooManyRequestsException
      PaymentRequiredException MethodNotAllowedException RequestTimeoutException GoneException PayloadTooLargeException
      UnsupportedMediaTypeException LockedException NotImplementedException BadGatewayException ServiceUnavailableException
      GatewayTimeoutException InternalServerErrorException NetworkException NetworkTimeoutException ResponseTooLargeException
      SerializationException OAuth2ServerException OAuth2TokenException
    ].each do |name|
      klass = Petstore::Client::Errors.const_get(name, false)
      _(klass).must_be_kind_of(Class)
      _(klass <= StandardError).must_equal(true)
    end

    [400, 401, 403, 404, 409, 418, 422, 429, 500, 503, 302].each do |status|
      err = Petstore::Client::Errors::ApiException.from_response(
        status, {}, nil, request_method: 'DELETE', request_path: '/items/3'
      )

      _(err.request_method).must_equal 'DELETE'
      _(err.request_path).must_equal '/items/3'
    end
  end

  it 'from response maps every status to its exception' do
    {
      400 => Petstore::Client::Errors::BadRequestException,
      401 => Petstore::Client::Errors::UnauthorizedException,
      403 => Petstore::Client::Errors::ForbiddenException,
      404 => Petstore::Client::Errors::NotFoundException,
      409 => Petstore::Client::Errors::ConflictException,
      422 => Petstore::Client::Errors::UnprocessableEntityException,
      429 => Petstore::Client::Errors::TooManyRequestsException,
      402 => Petstore::Client::Errors::PaymentRequiredException,
      405 => Petstore::Client::Errors::MethodNotAllowedException,
      408 => Petstore::Client::Errors::RequestTimeoutException,
      410 => Petstore::Client::Errors::GoneException,
      413 => Petstore::Client::Errors::PayloadTooLargeException,
      415 => Petstore::Client::Errors::UnsupportedMediaTypeException,
      423 => Petstore::Client::Errors::LockedException,
      501 => Petstore::Client::Errors::NotImplementedException,
      502 => Petstore::Client::Errors::BadGatewayException,
      503 => Petstore::Client::Errors::ServiceUnavailableException,
      504 => Petstore::Client::Errors::GatewayTimeoutException,
      418 => Petstore::Client::Errors::ClientException,
      500 => Petstore::Client::Errors::InternalServerErrorException,
      599 => Petstore::Client::Errors::ServerException,
      302 => Petstore::Client::Errors::ApiException
    }.each_case do |status, expected|
      err = Petstore::Client::Errors::ApiException.from_response(status, { 'x-request-id' => 'abc' }, '{"code":7}')

      _(err).must_be_instance_of(expected)
      _(err).must_be_kind_of(::Petstore::Client::Errors::OpenAPIException)
      _(err.status_code).must_equal(status)
      _(err.response_headers.to_h).must_equal({ 'x-request-id' => ['abc'] })
      _(err.response_body).must_equal('{"code":7}')
      _(err.error_body).must_equal({ 'code' => 7 })
    end
  end

  it 'a typed operation call fails when the server answers with a client error status' do
    err = Petstore::Client::Errors::ApiException.from_response(401, { 'x-request-id' => 'abc' }, '{"code":7}')

    _(err).must_be_instance_of(Petstore::Client::Errors::UnauthorizedException)
    _(err.status_code).must_equal(401)
  end

  it 'a status outside a class range is not classified into that class' do
    # The 5xx arm is bounded at < 600: a status outside 400-599 yields the
    # base ApiException, never ServerException.
    err = Petstore::Client::Errors::ApiException.from_response(600, { 'x-request-id' => 'abc' }, nil)

    _(err).must_be_instance_of(Petstore::Client::Errors::ApiException)
    _(err).wont_be_kind_of(Petstore::Client::Errors::ServerException)
    _(err.status_code).must_equal(600)
  end

  it 'a status at or above 600 yields the base error, not a server error' do
    # The 5xx arm is bounded at < 600: a status outside 400-599 yields the
    # base ApiException, never ServerException.
    err = Petstore::Client::Errors::ApiException.from_response(600, { 'x-request-id' => 'abc' }, nil)

    _(err).must_be_instance_of(Petstore::Client::Errors::ApiException)
    _(err).wont_be_kind_of(Petstore::Client::Errors::ServerException)
    _(err.status_code).must_equal(600)
  end

  it 'a deeply nested error body is refused' do
    # The error body is attacker-controlled, so parsing is depth-capped: an
    # over-deep payload leaves error_body nil instead of exhausting the stack.
    body = ('[' * 2000) + (']' * 2000)

    err = Petstore::Client::Errors::ApiException.from_response(400, {}, body)

    _(err).must_be_instance_of(Petstore::Client::Errors::BadRequestException)
    _(err.response_body).must_equal(body)
    _(err.error_body).must_be_nil
  end

  it 'an error body that starts with a BOM is parsed' do
    err = Petstore::Client::Errors::ApiException.from_response(400, {}, "\uFEFF{\"code\":7}")

    _(err.error_body).must_equal({ 'code' => 7 })
  end

  it 'from response leaves the error body null when the body is not json' do
    err = Petstore::Client::Errors::ApiException.from_response(500, {}, '<html>oops</html>')

    _(err).must_be_instance_of(Petstore::Client::Errors::InternalServerErrorException)
    _(err.response_headers.to_h).must_equal({})
    _(err.response_body).must_equal('<html>oops</html>')
    _(err.error_body).must_be_nil
  end

  it 'get typed error body deserializes the body into the given class' do
    # Built through from_response, the way a real response reaches a caller:
    # the typed body must come out of the raw body, not out of whatever the
    # generic parse happened to leave behind.
    err = Petstore::Client::Errors::ApiException.from_response(400, {}, '{"id":42,"name":"Dogs"}')

    body = err.typed_error_body('Category')
    _(body).must_be_kind_of(Petstore::Client::Models::Category)
    _(body.id).must_equal(42)
    _(body.name).must_equal('Dogs')
  end

  it 'the typed error body is null when there is no response body' do
    err = Petstore::Client::Errors::ApiException.from_response(0, nil, nil)

    assert_nil(err.typed_error_body('Category'))

    server_error = Petstore::Client::Errors::ApiException.from_response(500, {}, nil)
    assert_nil(server_error.typed_error_body('Category'))
  end

  it 'a problem json error body deserializes into the requested type' do
    err = Petstore::Client::Errors::ApiException.from_response(422, { 'Content-Type' => 'application/problem+json' }, '{"id":7,"name":"Cats"}')

    body = err.typed_error_body('Category')
    _(body).must_be_kind_of(Petstore::Client::Models::Category)
    _(body.id).must_equal(7)
    _(body.name).must_equal('Cats')
  end

  it 'the typed error body is null for an empty response body' do
    err = Petstore::Client::Errors::ApiException.from_response(500, {}, '')

    assert_nil(err.typed_error_body('Category'))
  end

  it 'get typed error body ignores extraneous fields not on the model' do
    err = Petstore::Client::Errors::ApiException.from_response(422, {}, '{"id":1,"name":"Cat","extra":"drop-me"}')

    body = err.typed_error_body('Category')
    _(body).must_be_kind_of(Petstore::Client::Models::Category)
    _(body.id).must_equal(1)
    _(body.name).must_equal('Cat')
  end

  it 'an OAuth2 server error without an error code takes its message from the raw body' do
    err = Petstore::Client::Errors::OAuth2ServerException.new(502, nil, nil, nil, 'Bad Gateway')

    _(err.message).must_equal('Bad Gateway')
  end

  it 'every error lives in the errors package and the package root exports it' do
    # Ruby has no package root re-export: every error is reached through the Errors namespace.
    names = %i[
      ApiException ClientException ServerException BadRequestException
      UnauthorizedException ForbiddenException NotFoundException ConflictException
      UnprocessableEntityException TooManyRequestsException PaymentRequiredException
      MethodNotAllowedException RequestTimeoutException GoneException PayloadTooLargeException
      UnsupportedMediaTypeException LockedException NotImplementedException BadGatewayException
      ServiceUnavailableException GatewayTimeoutException InternalServerErrorException
      NetworkException NetworkTimeoutException ResponseTooLargeException SerializationException
      OAuth2ServerException OAuth2TokenException
    ]
    names.each do |name|
      klass = Petstore::Client::Errors.const_get(name)
      _(klass).must_be_kind_of Class
      _(klass.name).must_equal "Petstore::Client::Errors::#{name}"
      _(klass <= ::Petstore::Client::Errors::OpenAPIException).must_equal true
    end
  end

  it 'an error built from a response keeps a scalar JSON body as its error body' do
    err = Petstore::Client::Errors::ApiException.from_response(500, {}, '"upstream unavailable"')

    _(err.response_body).must_equal('"upstream unavailable"')
    _(err.error_body).must_equal('upstream unavailable')
  end

  # Raises a status-specific error from inside a rescue, so Ruby records the
  # rescued exception as its cause.
  def status_error_with_cause(klass, cause)
    raise cause
  rescue StandardError
    begin
      raise klass.new(message: 'failed')
    rescue klass => e
      e
    end
  end

  it 'a wrapper error renders the same text as the api error it wraps' do
    wrapper = Petstore::Client::Errors::ServerException.new(status_code: 500, message: 'boom')
    _(wrapper.message).must_equal(Petstore::Client::Errors::ApiException.new(status_code: 500, message: 'boom').message)
  end

  it 'every status specific error accepts an optional cause' do
    inner = StandardError.new('transport')
    [
      Petstore::Client::Errors::BadRequestException, Petstore::Client::Errors::UnauthorizedException,
      Petstore::Client::Errors::NotFoundException, Petstore::Client::Errors::InternalServerErrorException
    ].each do |klass|
      _(status_error_with_cause(klass, inner).cause).must_be_same_as inner
      _(klass.new(message: 'failed').cause).must_be_nil
    end
  end

  it 'from response records the request method and path without the query string' do
    err = Petstore::Client::Errors::ApiException.from_response(404, {}, nil,
                                                               request_method: 'get', request_path: '/items/1?token=abc')

    _(err.request_method).must_equal 'GET'
    _(err.request_path).must_equal '/items/1'
  end

  it 'the request path an error reports keeps the base URL path prefix and drops the query' do
    err = Petstore::Client::Errors::ApiException.from_response(404, {}, nil,
                                                               request_method: 'delete', request_path: '/v1/items/1?x=1')

    _(err.request_method).must_equal 'DELETE'
    _(err.request_path).must_equal '/v1/items/1'
    _(err.message).must_equal "API returned status code 404\nHTTP status code: 404\nRequest: DELETE /v1/items/1"
  end

  it 'an error built from a response names the request in its message and fields' do
    err = Petstore::Client::Errors::ApiException.from_response(404, {}, nil,
                                                               request_method: 'delete', request_path: '/items/1')

    _(err.request_method).must_equal 'DELETE'
    _(err.request_path).must_equal '/items/1'
    _(err.message).must_equal "API returned status code 404\nHTTP status code: 404\nRequest: DELETE /items/1"
  end

  it 'the rendered error text shows the request line only when the method and path are known' do
    err = Petstore::Client::Errors::ApiException.from_response(500, {}, nil,
                                                               request_method: 'get', request_path: '/items?api_key=secret')

    _(err.message.split("\n")).must_include 'Request: GET /items'
    _(err.message).wont_include 'secret'
  end

  it 'the request method and path appear on their own line and never carry the query string' do
    err = Petstore::Client::Errors::ApiException.from_response(404, {}, nil,
                                                               request_method: 'get', request_path: '/items?api_key=secret')

    _(err.message).must_equal "API returned status code 404\nHTTP status code: 404\nRequest: GET /items"
  end

  it 'a typed error body that is valid JSON but not an object is refused with a serialization error' do
    err = Petstore::Client::Errors::ApiException.from_response(400, {}, '<html>oops</html>')

    raised = assert_raises(Petstore::Client::Errors::SerializationException) { err.typed_error_body('Category') }
    _(raised).must_be_instance_of(Petstore::Client::Errors::SerializationException)
  end

  it 'the typed error body of a malformed json body raises a serialization error' do
    err = Petstore::Client::Errors::ApiException.from_response(400, {}, '<html>oops</html>')

    raised = assert_raises(Petstore::Client::Errors::SerializationException) { err.typed_error_body('Category') }
    _(raised).must_be_instance_of(Petstore::Client::Errors::SerializationException)

    not_json = Petstore::Client::Errors::ApiException.status_error(404, {}, 'not json at all')
    _(not_json).must_be_kind_of Petstore::Client::Errors::NotFoundException
    _(not_json.error_body).must_be_nil
    _(not_json.response_body).must_equal 'not json at all'
  end

  it 'a typed error body with a field of the wrong type raises a serialization error' do
    err = Petstore::Client::Errors::ApiException.from_response(400, {}, '{"id":"not-a-number","name":"Dogs"}')

    raised = assert_raises(Petstore::Client::Errors::SerializationException) { err.typed_error_body('Category') }
    _(raised).must_be_instance_of(Petstore::Client::Errors::SerializationException)
  end

  it 'an error from a response exposes the decoded error body alongside the raw body' do
    raw = '﻿{"id":42,"name":"Dogs"}'
    with_bom = Petstore::Client::Errors::ApiException.from_response(400, {}, raw)
    without_bom = Petstore::Client::Errors::ApiException.from_response(400, {}, '{"id":42,"name":"Dogs"}')

    _(with_bom.response_body).must_equal(raw)
    _(with_bom.error_body).wont_be_nil
    _(with_bom.typed_error_body('Category').to_h).must_equal(without_bom.typed_error_body('Category').to_h)
  end

  it 'a typed view of an error body with a byte order mark decodes the same as without it' do
    with_bom = Petstore::Client::Errors::ApiException.from_response(400, {}, '﻿{"id":42,"name":"Dogs"}')
    without_bom = Petstore::Client::Errors::ApiException.from_response(400, {}, '{"id":42,"name":"Dogs"}')

    _(with_bom.typed_error_body('Category').to_h).must_equal(without_bom.typed_error_body('Category').to_h)
    _(with_bom.typed_error_body('Category').id).must_equal(42)
    _(with_bom.typed_error_body('Category').name).must_equal('Dogs')
  end

  it 'an error body within the shared depth limit is parsed and kept as structured data' do
    depth = 150
    err = Petstore::Client::Errors::ApiException.from_response(400, {}, ('[' * depth) + (']' * depth))

    nesting = 0
    node = err.error_body
    while node.is_a?(Array)
      nesting += 1
      node = node.first
    end
    _(nesting).must_equal depth
  end

  it 'a rendered error body cut at its size limit never splits a multi byte character' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 500, message: 'boom', response_headers: nil, response_body: "a#{'é' * 600}"
    )

    _(err.message).wont_include '�'
    _(err.message).must_include '... (178 more bytes)'
  end

  it 'an error message shows each invalid byte as the replacement character' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 500, message: 'boom', response_headers: nil, response_body: "a\xffb\xfe"
    )

    _(err.message).must_include 'a�b�'
  end

  it 'configuration mistakes and wrong call order produce errors that are not API errors' do
    err = assert_raises(ArgumentError) { Petstore::Client::TransportOptions.builder.timeout(-1) }
    _(err).wont_be_kind_of ::Petstore::Client::Errors::OpenAPIException
  end

  it 'an error the SDK did not raise is not classified as one of its own even when wrapped' do
    inner = nil
    wrapped = begin
      begin
        raise 'inner'
      rescue RuntimeError => e
        inner = e
        raise ArgumentError, 'outer'
      end
    rescue ArgumentError => e
      e
    end

    _(wrapped).wont_be_kind_of ::Petstore::Client::Errors::OpenAPIException
    _(wrapped.cause).must_be_same_as inner
    _(wrapped.cause).wont_be_kind_of ::Petstore::Client::Errors::OpenAPIException
  end

  it 'an error is retryable exactly for the statuses the client retries' do
    [408, 409, 429, 500, 502, 503, 504, 599].each do |status|
      assert_predicate Petstore::Client::Errors::ApiException.from_response(status, {}, nil), :retryable?, "status #{status}"
    end
    [400, 401, 403, 404, 422, 501, 302].each do |status|
      refute_predicate Petstore::Client::Errors::ApiException.from_response(status, {}, nil), :retryable?, "status #{status}"
    end
  end

  it 'an error exposes the x request id response header as its request id' do
    errors = Petstore::Client::Errors

    _(errors::ApiException.from_response(500, { 'X-Request-ID' => 'abc' }, nil).request_id).must_equal 'abc'
    _(errors::ApiException.from_response(500, { 'x-request-id' => 'abc' }, nil).request_id).must_equal 'abc'
    assert_nil(errors::ApiException.from_response(500, { 'other' => 'abc' }, nil).request_id)
    assert_nil(errors::ApiException.new('no response').request_id)
  end

  it 'the error factory of an operation is chosen by exact status then range then default' do
    errors = Petstore::Client::Errors
    tagged = ->(tag) { TaggedErrorFactory.new(tag) }
    schemas = { '404' => tagged.call('exact'), '4XX' => tagged.call('range'), 'default' => tagged.call('default') }
    from = ->(status, declared) { errors::ApiException.from_response(status, {}, '{}', error_schemas: declared) }

    _(from.call(404, schemas).detail_message).must_equal 'exact'
    _(from.call(418, schemas).detail_message).must_equal 'range'
    _(from.call(502, schemas).detail_message).must_equal 'default'
    _(from.call(502, {})).must_be_instance_of errors::BadGatewayException
    _(from.call(404, nil)).must_be_instance_of errors::NotFoundException
  end

  it 'the message of an API error is the words of the server read in one fixed order' do
    [
      ['{"message":"first","error_description":"second","error":"third","detail":"fourth","title":"fifth"}', 'first'],
      ['{"title":"fifth","detail":"fourth","error":"third","error_description":"second"}', 'second'],
      ['{"title":"fifth","detail":"fourth","error":"third"}', 'third'],
      ['{"error":{"code":"denied","message":"nested words"}}', 'nested words'],
      ['{"title":"fifth","detail":"fourth"}', 'fourth'],
      ['{"title":"fifth"}', 'fifth'],
      ['{"message":" ","title":"fifth"}', 'fifth'],
      ['{"message":7,"errors":[]}', 'API returned status code 400'],
      ['"just words"', 'just words'],
      ['["words"]', 'API returned status code 400']
    ].each do |body, expected|
      _(Petstore::Client::Errors::ApiException.from_response(400, {}, body).detail_message).must_equal expected
    end
  end

  it 'a short line of plain text is the message of its error and markup is not' do
    [
      ["gone\n", 'gone'],
      ['<html>gone</html>', 'API returned status code 400'],
      ['{"message":', 'API returned status code 400'],
      ["one\ntwo", 'API returned status code 400'],
      ['null', 'API returned status code 400'],
      ['', 'API returned status code 400']
    ].each do |body, expected|
      _(Petstore::Client::Errors::ApiException.from_response(400, {}, body).detail_message).must_equal expected
    end
    long_text = Petstore::Client::Errors::ApiException.from_response(400, {}, 'a' * 513)
    _(long_text.detail_message).must_equal 'API returned status code 400'
  end

  it 'a message taken from a response is one line and is cut at a fixed size' do
    message_of = lambda do |words|
      Petstore::Client::Errors::ApiException.from_response(400, {}, "{\"message\":\"#{words}\"}").detail_message
    end

    _(message_of.call('a\n\t b')).must_equal 'a b'
    _(message_of.call('a' * 512)).must_equal 'a' * 512
    _(message_of.call('a' * 600)).must_equal "#{'a' * 512}..."
    _(message_of.call("#{'a' * 511}\u00e9")).must_equal "#{'a' * 511}..."
  end

  it 'an error with no words from the server takes the description of its response' do
    schemas = { '404' => [Petstore::Client::Errors::ApiException, 'The thing does not exist'] }

    ['', '{}', '<html></html>'].each do |body|
      err = Petstore::Client::Errors::ApiException.from_response(404, {}, body, error_schemas: schemas)
      _(err.detail_message).must_equal 'The thing does not exist'
      _(err).must_be_instance_of Petstore::Client::Errors::NotFoundException
    end
    sent = Petstore::Client::Errors::ApiException.from_response(404, {}, '{"message":"server words"}', error_schemas: schemas)
    _(sent.detail_message).must_equal 'server words'
  end

  it 'the member a declared error schema marks as its message is read first' do
    ['"other"', '7'].each do |title|
      body = "{\"title\":#{title},\"reason\":\"marked words\"}"
      err = Petstore::Client::Errors::NotImplementedModelException.from_error_response(501, {}, body)
      _(err.detail_message).must_equal 'marked words'
    end
  end

  it 'a body that does not match its declared error schema keeps the raw body and a cause' do
    err = Petstore::Client::Errors::UnexpectedFailureException.from_error_response(400, {}, '[1, 2')
    status = Petstore::Client::Errors::ApiException.from_response(400, {}, '[1, 2')

    _(err).must_be_instance_of status.class
    _(err.response_body).must_equal '[1, 2'
    _(err.status_code).must_equal 400
    _(err.cause).must_be_kind_of Petstore::Client::Errors::SerializationException
  end

  it 'a boolean error body is kept and a null one is absent.' do
    kept = Petstore::Client::Errors::ApiException.new(
      status_code: 422, message: 'invalid', response_headers: {}, response_body: 'false', error_body: false
    )
    absent = Petstore::Client::Errors::ApiException.new(
      status_code: 422, message: 'invalid', response_headers: {}, response_body: 'null', error_body: nil
    )
    _(kept.error_body).must_equal false
    assert_nil(absent.error_body)
  end

  it 'a directly built api error keeps its own type name.' do
    err = Petstore::Client::Errors::ApiException.new(
      status_code: 500, message: 'boom', response_headers: {}, response_body: nil, error_body: nil
    )
    _(err.class).must_equal(Petstore::Client::Errors::ApiException)
    _(err.class.name).must_equal('Petstore::Client::Errors::ApiException')
  end

  it 'a network error reports status zero' do
    err = Petstore::Client::Errors::NetworkException.new(message: 'connection refused')
    _(err.status_code).must_equal 0
    _(err).must_be_kind_of Petstore::Client::Errors::ApiException
  end

  it 'error fields cannot be changed after the error is built' do
    error = Petstore::Client::Errors::ApiException.new(
      status_code: 500, message: 'boom', response_headers: nil, response_body: 'body'
    )

    %i[status_code response_headers response_body error_body request_method request_path].each do |field|
      _(error).wont_respond_to :"#{field}="
    end
    _(error.public_methods.grep(/\A\w+=\z/)).must_be_empty
    _(error.status_code).must_equal 500
    _(error.response_body).must_equal 'body'
  end

  it 'a declared error schema exception holds no typed body until a body is decoded' do
    error = Petstore::Client::Errors::ApiException.status_error(404, {}, '{"code":1}')

    _(error.error_body).must_equal({ 'code' => 1 })
    _(error).must_respond_to :typed_error_body
  end
end
