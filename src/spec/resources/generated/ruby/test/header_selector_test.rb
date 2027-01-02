# frozen_string_literal: true

require 'test_helper'
require 'petstore/client/header_selector'

describe Petstore::Client::HeaderSelector do
  before do
    @header_selector = Petstore::Client::HeaderSelector.new
  end

  it 'the internal helper types are hidden from the public documentation' do
    root = File.expand_path('..', File.dirname(__FILE__))
    %w[header_selector.rb value_serializer.rb event_stream.rb].each do |file|
      source = File.read(File.join(root, 'lib', 'petstore/client', file))
      _(source).must_match(/^  # @api private\n  (?:class|module) /)
    end
  end

  describe '#json_mime?' do
    it 'returns true for application json with a charset' do
      _(@header_selector.json_mime?('application/json; charset=UTF-8')).must_equal(true)
    end

    it 'application json in any letter case is recognised as a json media type' do
      _(@header_selector.json_mime?('APPLICATION/JSON')).must_equal(true)
    end

    it 'returns true for vendor JSON types' do
      _(@header_selector.json_mime?('application/vnd.api+json')).must_equal(true)
      _(@header_selector.json_mime?('application/vnd.company+json')).must_equal(true)
      _(@header_selector.json_mime?('application/hal+json')).must_equal(true)
    end

    it 'returns false for text html' do
      _(@header_selector.json_mime?('text/html')).must_equal(false)
    end

    it 'returns false for application xml' do
      _(@header_selector.json_mime?('application/xml')).must_equal(false)
    end

    it 'returns false for application octet stream' do
      _(@header_selector.json_mime?('application/octet-stream')).must_equal(false)
    end

    it 'a null media type is not a JSON media type' do
      _(@header_selector.json_mime?(nil)).must_equal(false)
    end

    it 'returns false for empty string' do
      _(@header_selector.json_mime?('')).must_equal(false)
    end

    it 'JSON media types are recognised and other media types are not' do
      _(@header_selector.json_mime?('application/json')).must_equal(true)
      _(@header_selector.json_mime?('application/json; charset=utf-8')).must_equal(true)
      _(@header_selector.json_mime?('application/vnd.api+json')).must_equal(true)
      _(@header_selector.json_mime?('application/xml')).must_equal(false)
      _(@header_selector.json_mime?('text/plain')).must_equal(false)
      _(@header_selector.json_mime?('')).must_equal(false)
      _(@header_selector.json_mime?('application/octet-stream')).must_equal(false)
      _(@header_selector.json_mime?('application/hal+json')).must_equal(true)
    end

    it 'a media type is matched without its parameters and in any letter case' do
      _(@header_selector.json_mime?('Application/JSON; Charset=UTF-8')).must_equal(true)
      _(@header_selector.json_mime?('APPLICATION/JSON')).must_equal(true)
      _(@header_selector.json_mime?('Application/Octet-Stream; charset=utf-8')).must_equal(false)
    end
  end

  describe '#select_headers' do
    it 'sets Accept header when accepts provided' do
      headers = @header_selector.select_headers(
        ['application/json'],
        'application/json',
        false
      )
      _(headers['Accept']).must_equal('application/json')
    end

    it 'filters out empty and blank entries' do
      headers = @header_selector.select_headers(
        ['', '   ', 'application/json'],
        'application/json',
        false
      )
      _(headers['Accept']).must_equal('application/json')
    end

    it 'does not set Accept header for empty accepts' do
      headers = @header_selector.select_headers(
        [],
        'application/json',
        false
      )
      _(headers['Accept']).must_be_nil
    end

    it 'sets Content-Type header when not multipart' do
      headers = @header_selector.select_headers(
        ['application/json'],
        'application/json',
        false
      )
      _(headers['Content-Type']).must_equal('application/json')
    end

    it 'does not set Content-Type header when multipart' do
      headers = @header_selector.select_headers(
        ['application/json'],
        'application/json',
        true
      )
      _(headers['Content-Type']).must_be_nil
    end

    it 'defaults Content-Type to application json when empty' do
      headers = @header_selector.select_headers(
        ['application/json'],
        '',
        false
      )
      _(headers['Content-Type']).must_equal('application/json')
    end

    it 'the Content-Type defaults to application/json when none is given' do
      headers = @header_selector.select_headers(
        ['application/json'],
        nil,
        false
      )
      _(headers['Content-Type']).must_equal('application/json')
    end

    it 'returns single accept as is' do
      headers = @header_selector.select_headers(
        ['application/json'],
        'application/json',
        false
      )
      _(headers['Accept']).must_equal('application/json')
    end

    it 'returns single non JSON accept as is' do
      headers = @header_selector.select_headers(
        ['text/html'],
        'application/json',
        false
      )
      _(headers['Accept']).must_equal('text/html')
    end

    it 'should join non JSON types in declaration order' do
      headers = @header_selector.select_headers(
        %w[text/html text/plain],
        'application/json',
        false
      )
      _(headers['Accept']).must_equal('text/html, text/plain')
    end

    it 'does not reorder or prioritize JSON types' do
      headers = @header_selector.select_headers(
        %w[text/html application/vnd.api+json application/json],
        'application/json',
        false
      )
      _(headers['Accept']).must_equal('text/html, application/vnd.api+json, application/json')
    end

    it 'filters out empty entries' do
      headers = @header_selector.select_headers(
        ['', 'application/json', nil],
        'application/json',
        false
      )
      _(headers['Accept']).must_equal('application/json')
    end

    it 'drops whitespace only entries' do
      headers = @header_selector.select_headers(
        ['   ', 'application/json'],
        'application/json',
        false
      )
      _(headers['Accept']).must_equal('application/json')
    end
  end

  describe '#select_accept_header (private)' do
    it 'does not set Accept header for null accepts' do
      headers = @header_selector.select_headers(nil, 'application/json', false)
      _(headers['Accept']).must_be_nil
      _(@header_selector.send(:select_accept_header, nil)).must_be_nil
    end

    it 'the Accept header is empty when every entry is blank' do
      _(@header_selector.send(:select_accept_header, ['', nil])).must_equal('')
    end

    it 'returns empty string for empty accept array' do
      _(@header_selector.send(:select_accept_header, [])).must_equal('')
    end

    it 'joins media types in declaration order with a comma' do
      result = @header_selector.send(:select_accept_header, %w[image/jpeg image/png application/json])
      _(result).must_equal('image/jpeg, image/png, application/json')
    end

    it 'the Accept header lists media types without quality weights' do
      result = @header_selector.send(:select_accept_header, %w[text/html text/plain])
      _(result).must_equal('text/html, text/plain')
      _(result).wont_include('q=')
    end
  end
end
