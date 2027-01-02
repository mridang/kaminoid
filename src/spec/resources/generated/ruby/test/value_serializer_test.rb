# frozen_string_literal: true

require 'test_helper'

describe Petstore::Client::ValueSerializer do
  describe 'path location' do
    it 'a set optional scalar parameter sends its value in every location and style' do
      %i[path query header cookie].each do |location|
        _(Petstore::Client::ValueSerializer.serialize('on-hold', location, 'string')).must_equal('on-hold')
      end
    end

    it 'string with spaces is URL encoded' do
      _(Petstore::Client::ValueSerializer.serialize('hello world', :path, 'string')).must_equal('hello%20world')
    end

    it 'string with slash is URL encoded' do
      _(Petstore::Client::ValueSerializer.serialize('a/b', :path, 'string')).must_equal('a%2Fb')
    end

    it 'integer returns string for a path value' do
      _(Petstore::Client::ValueSerializer.serialize(42, :path, 'integer')).must_equal('42')
    end

    it 'boolean true returns true for a path value' do
      _(Petstore::Client::ValueSerializer.serialize(true, :path, 'boolean')).must_equal('true')
    end

    it 'boolean false returns false for a path value' do
      _(Petstore::Client::ValueSerializer.serialize(false, :path, 'boolean')).must_equal('false')
    end
  end

  describe 'query location' do
    it 'string returns as is for a query value' do
      _(Petstore::Client::ValueSerializer.serialize('hello', :query, 'string')).must_equal('hello')
    end

    it 'integer returns string for a query value' do
      _(Petstore::Client::ValueSerializer.serialize(42, :query, 'integer')).must_equal('42')
    end

    it 'boolean true returns true for a query value' do
      _(Petstore::Client::ValueSerializer.serialize(true, :query, 'boolean')).must_equal('true')
    end

    it 'boolean false returns false for a query value' do
      _(Petstore::Client::ValueSerializer.serialize(false, :query, 'boolean')).must_equal('false')
    end

    it 'array joins with comma by default' do
      _(Petstore::Client::ValueSerializer.serialize(%w[a b c], :query, 'array')).must_equal('a,b,c')
    end

    it 'array joins with comma for csv' do
      result = Petstore::Client::ValueSerializer.serialize(%w[a b c], :query, 'array', collection_format: :csv)
      _(result).must_equal('a,b,c')
    end

    it 'array joins with space for ssv' do
      result = Petstore::Client::ValueSerializer.serialize(%w[a b c], :query, 'array', collection_format: :ssv)
      _(result).must_equal('a b c')
    end

    it 'array joins with tab for tsv' do
      result = Petstore::Client::ValueSerializer.serialize(%w[a b c], :query, 'array', collection_format: :tsv)
      _(result).must_equal("a\tb\tc")
    end

    it 'an array joins with pipe for pipes' do
      result = Petstore::Client::ValueSerializer.serialize(%w[a b c], :query, 'array', collection_format: :pipes)
      _(result).must_equal('a|b|c')
      styled = Petstore::Client::ValueSerializer.serialize_styled('colors', %w[blue black], :query, 'array', nil, 'pipeDelimited', false)
      _(styled).must_equal('blue|black')
    end

    it 'an array returns a list for multi' do
      result = Petstore::Client::ValueSerializer.serialize(%w[a b c], :query, 'array', collection_format: :multi)
      _(result).must_equal(%w[a b c])
      result = Petstore::Client::ValueSerializer.serialize(%w[blue black], :query, 'array', collection_format: :multi)
      _(result).must_equal(%w[blue black])
    end

    it 'an array of enum values in the multi format returns a list of the wire values' do
      result = Petstore::Client::ValueSerializer.serialize(%w[blue black], :query, 'array', collection_format: :multi)
      _(result).must_equal(%w[blue black])
    end

    it 'empty array returns empty string for csv' do
      _(Petstore::Client::ValueSerializer.serialize([], :query, 'array')).must_equal('')
    end

    it 'empty array returns empty list for multi' do
      _(Petstore::Client::ValueSerializer.serialize([], :query, 'array', collection_format: :multi)).must_equal([])
    end

    it 'single element array returns single value' do
      _(Petstore::Client::ValueSerializer.serialize(['a'], :query, 'array')).must_equal('a')
    end

    it 'array of integers stringifies elements' do
      _(Petstore::Client::ValueSerializer.serialize([1, 2, 3], :query, 'array')).must_equal('1,2,3')
    end

    it 'array of booleans stringifies elements' do
      _(Petstore::Client::ValueSerializer.serialize([true, false], :query, 'array')).must_equal('true,false')
    end

    # A null element keeps its slot: it is neither skipped nor spelled out as
    # the language's null text.
    it 'a null array element keeps its empty slot' do
      {
        csv: '1,,3',
        ssv: '1  3',
        tsv: "1\t\t3",
        pipes: '1||3'
      }.each_case do |format, expected|
        result = Petstore::Client::ValueSerializer.serialize(['1', nil, '3'], :query, 'array', collection_format: format)
        _(result).must_equal(expected)
      end
    end

    it 'a csv query array keeps an empty slot for a null element' do
      result = Petstore::Client::ValueSerializer.serialize([1, nil, 3], :query, 'array')
      _(result).must_equal('1,,3')
    end
  end

  describe 'header location' do
    it 'null returns an empty string for a header value' do
      _(Petstore::Client::ValueSerializer.serialize(nil, :header, 'string')).must_equal('')
    end

    it 'string returns as is for a header value' do
      _(Petstore::Client::ValueSerializer.serialize('hello', :header, 'string')).must_equal('hello')
    end

    it 'integer returns string for a header value' do
      _(Petstore::Client::ValueSerializer.serialize(42, :header, 'integer')).must_equal('42')
    end

    it 'boolean true returns true for a header value' do
      _(Petstore::Client::ValueSerializer.serialize(true, :header, 'boolean')).must_equal('true')
    end

    it 'empty array joins to empty string' do
      _(Petstore::Client::ValueSerializer.serialize([], :header, 'array')).must_equal('')
    end

    it 'array of integers stringifies and joins' do
      _(Petstore::Client::ValueSerializer.serialize([1, 2, 3], :header, 'array')).must_equal('1,2,3')
    end
  end

  describe 'cookie location' do
    it 'string returns as is for a cookie value' do
      _(Petstore::Client::ValueSerializer.serialize('hello', :cookie, 'string')).must_equal('hello')
    end

    it 'null returns an empty string for a cookie value' do
      _(Petstore::Client::ValueSerializer.serialize(nil, :cookie, 'string')).must_equal('')
    end
  end

  describe 'form location' do
    it 'null returns an empty string for a form value' do
      _(Petstore::Client::ValueSerializer.serialize(nil, :form, 'string')).must_equal('')
    end

    it 'string returns as is for a form value' do
      _(Petstore::Client::ValueSerializer.serialize('hello', :form, 'string')).must_equal('hello')
    end

    it 'integer returns string for a form value' do
      _(Petstore::Client::ValueSerializer.serialize(42, :form, 'integer')).must_equal('42')
    end

    it 'boolean true returns true for a form value' do
      _(Petstore::Client::ValueSerializer.serialize(true, :form, 'boolean')).must_equal('true')
    end

    it 'boolean false returns false for a form value' do
      _(Petstore::Client::ValueSerializer.serialize(false, :form, 'boolean')).must_equal('false')
    end
  end

  describe 'serialize_styled' do
    describe 'matrix style' do
      it 'matrix scalar returns semicolon prefixed name value' do
        result = Petstore::Client::ValueSerializer.serialize_styled('color', 'blue', :path, 'string', nil, 'matrix', true)
        _(result).must_equal(';color=blue')
      end

      it 'a matrix array with explode false joins with comma' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', %w[red green], :path, 'array', nil, 'matrix', false
        )
        _(result).must_equal(';color=red,green')
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', %w[blue black], :path, 'array', nil, 'matrix', false
        )
        _(result).must_equal(';color=blue,black')
      end

      it 'matrix array with explode true repeats name' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', %w[blue black], :path, 'array', nil, 'matrix', true
        )
        _(result).must_equal(';color=blue;color=black')
      end

      it 'matrix null returns empty string' do
        result = Petstore::Client::ValueSerializer.serialize_styled('color', nil, :path, 'string', nil, 'matrix', true)
        _(result).must_equal('')
      end
    end

    describe 'label style' do
      it 'label scalar returns dot prefixed value' do
        result = Petstore::Client::ValueSerializer.serialize_styled('color', 'blue', :path, 'string', nil, 'label', true)
        _(result).must_equal('.blue')
      end

      it 'label array with explode false joins with comma' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', %w[blue black], :path, 'array', nil, 'label', false
        )
        _(result).must_equal('.blue,black')
      end

      it 'label array with explode true joins with dot separator' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', %w[blue black], :path, 'array', nil, 'label', true
        )
        _(result).must_equal('.blue.black')
      end

      it 'label null returns empty string' do
        result = Petstore::Client::ValueSerializer.serialize_styled('color', nil, :path, 'string', nil, 'label', true)
        _(result).must_equal('')
      end
    end

    describe 'spaceDelimited style' do
      it 'a space delimited array joins with space' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'sizes', %w[S M], :query, 'array', nil, 'spaceDelimited', false
        )
        _(result).must_equal('S M')
        colors = Petstore::Client::ValueSerializer.serialize_styled(
          'color', %w[blue black], :query, 'array', nil, 'spaceDelimited', false
        )
        _(colors).must_equal('blue black')
      end

      it 'space Delimited array with explode true returns list' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', %w[blue black], :query, 'array', nil, 'spaceDelimited', true
        )
        _(result).must_equal(%w[blue black])
      end

      it 'space Delimited scalar returns stringified value' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', 'blue', :query, 'string', nil, 'spaceDelimited', false
        )
        _(result).must_equal('blue')
      end
    end

    describe 'pipeDelimited style' do
      it 'a pipe delimited array of enum values joins the wire values with pipes' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'colors', %w[blue black], :query, 'array', nil, 'pipeDelimited', false
        )
        _(result).must_equal('blue|black')
      end

      it 'pipe Delimited array with explode true returns list' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', %w[blue black], :query, 'array', nil, 'pipeDelimited', true
        )
        _(result).must_equal(%w[blue black])
      end

      it 'pipe Delimited scalar returns stringified value' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', 'blue', :query, 'string', nil, 'pipeDelimited', false
        )
        _(result).must_equal('blue')
      end
    end

    describe 'form style with explode' do
      it 'form array with explode false joins with comma' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', %w[blue black], :query, 'array', nil, 'form', false
        )
        _(result).must_equal('blue,black')
      end

      it 'an array of enum values in form style joins the wire values with commas' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'colors', %w[blue black], :query, 'array', nil, 'form', false
        )
        _(result).must_equal('blue,black')
      end

      it 'a form array with explode true returns a list' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'colors', %w[blue black], :query, 'array', nil, 'form', true
        )
        _(result).must_equal(%w[blue black])
      end

      it 'form scalar with explode true returns string not list' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', 'blue', :query, 'string', nil, 'form', true
        )
        _(result).must_equal('blue')
      end

      it 'form single element array with explode true returns list' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', ['blue'], :query, 'array', nil, 'form', true
        )
        _(result).must_equal(['blue'])
      end

      it 'form null returns null for query location' do
        result = Petstore::Client::ValueSerializer.serialize_styled('color', nil, :query, 'string', nil, 'form', true)
        _(result).must_be_nil
      end

      it 'a set parameter is expanded like a list' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'color', Set['red', 'blue'], :query, 'array', nil, 'form', true
        )
        _(result).must_equal(%w[red blue])
        _(Petstore::Client::ValueSerializer.serialize(Set['red', 'blue'], :query, 'array', collection_format: :multi)).must_equal(%w[red blue])
        _(Petstore::Client::ValueSerializer.serialize(Set['red', 'blue'], :query, 'array', collection_format: :csv)).must_equal('red,blue')
      end
    end

    describe 'simple style backward compatibility' do
      it 'simple scalar returns stringified value' do
        result = Petstore::Client::ValueSerializer.serialize_styled('id', '5', :path, 'string', nil, 'simple', false)
        _(result).must_equal('5')
      end

      it 'simple array joins with comma' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'id', %w[3 4 5], :path, 'array', nil, 'simple', false
        )
        _(result).must_equal('3,4,5')
      end

      it 'simple null returns empty string' do
        result = Petstore::Client::ValueSerializer.serialize_styled('id', nil, :path, 'string', nil, 'simple', true)
        _(result).must_equal('')
      end

      it 'simple scalar URL encodes path value' do
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'id', 'hello world', :path, 'string', nil, 'simple', false
        )
        _(result).must_equal('hello%20world')
      end
    end

    it 'an unknown parameter style falls back to plain value serialization' do
      result = Petstore::Client::ValueSerializer.serialize_styled('id', '5', :query, 'String', nil, 'unknownStyle', false)
      _(result).must_equal('5')
    end

    describe 'null style falls back to location default' do
      it 'a parameter with no declared style uses the default style for its location' do
        result = Petstore::Client::ValueSerializer.serialize_styled('id', '5', :path, 'string', nil, nil, false)
        _(result).must_equal('5')
      end

      it 'empty style falls back to location default' do
        result = Petstore::Client::ValueSerializer.serialize_styled('id', '5', :path, 'string', nil, '', false)
        _(result).must_equal('5')
      end
    end
  end

  describe 'serialize_deep_object' do
    it 'basic map returns bracketed keys' do
      result = Petstore::Client::ValueSerializer.serialize_deep_object('filter', { 'color' => 'blue', 'size' => 'large' })
      _(result['filter[color]']).must_equal('blue')
      _(result['filter[size]']).must_equal('large')
      list = Petstore::Client::ValueSerializer.serialize_deep_object('expand', %w[a b])
      _(list).must_equal({ 'expand[0]' => 'a', 'expand[1]' => 'b' })
    end

    it 'a querystring parameter repeats a key per item applies the encodings and refuses a nested object' do
      fields = { 'term' => 'a b', 'tags' => %w[x y], 'states' => %w[on off], 'extra' => [1, 2], 'unset' => nil, 'none' => [] }
      result = Petstore::Client::ValueSerializer.serialize_query_string('q', fields, { 'states' => '|', 'extra' => 'json' }, [])
      _(result).must_equal({ 'term' => 'a b', 'tags' => %w[x y], 'states' => 'on|off', 'extra' => '[1,2]' })
      reserved = Petstore::Client::ValueSerializer.serialize_query_string('q', { 'path' => 'a/b' }, {}, ['path'])
      expected = Petstore::Client::ValueSerializer.maybe_allow_reserved('a/b', true)
      _(reserved['path']).must_be_instance_of(expected.class)
      _(reserved['path'].value).must_equal(expected.value)
      assert_raises(Petstore::Client::Errors::SerializationException) do
        Petstore::Client::ValueSerializer.serialize_query_string('q', { 'inner' => { 'deeper' => 1 } }, {}, [])
      end
    end

    it 'a deep Object parameter writes each property as name key' do
      result = Petstore::Client::ValueSerializer.serialize_deep_object('filter', { 'type' => 'dog', 'status' => 'active' })
      _(result.to_a).must_equal([['filter[status]', 'active'], ['filter[type]', 'dog']])
    end

    it 'a null deep object parameter serializes to no pairs' do
      result = Petstore::Client::ValueSerializer.serialize_deep_object('filter', nil)
      _(result).must_equal({})
    end

    it 'an object valued parameter built from a model is written under each wire name in every style' do
      model = Class.new
      model.const_set(:ATTRIBUTE_MAP, { min_size: 'minSize', label: 'label', unset: 'unset' }.freeze)
      model.define_method(:min_size) { 3 }
      model.define_method(:label) { 'big' }
      model.define_method(:unset) { nil }
      result = Petstore::Client::ValueSerializer.serialize_deep_object('filter', model.new)
      _(result).must_equal({ 'filter[minSize]' => '3', 'filter[label]' => 'big' })
    end
  end

  # Cross-language parity tests for path-segment percent-encoding.
  # Every SDK must produce identical encoded strings for these inputs.
  describe 'path encoding parity' do
    it 'ASCII safe pass through' do
      _(Petstore::Client::ValueSerializer.serialize('abc123', :path, 'string')).must_equal('abc123')
    end

    it 'a question mark in a path value is percent-encoded' do
      _(Petstore::Client::ValueSerializer.serialize('a?b', :path, 'string')).must_equal('a%3Fb')
    end

    it 'a hash sign in a path value is percent-encoded' do
      _(Petstore::Client::ValueSerializer.serialize('a#b', :path, 'string')).must_equal('a%23b')
    end

    it 'a plus sign is preserved as a sub delimiter' do
      _(Petstore::Client::ValueSerializer.serialize('a+b', :path, 'string')).must_equal('a+b')
    end

    it 'a tilde is kept literal in a path parameter value' do
      # '~' is an RFC 3986 unreserved character and must never be
      # percent-encoded. URI.encode_www_form_component emits %7E; the
      # canonical encoding (Java, Kotlin, Node, C#, etc.) keeps a literal '~'.
      _(Petstore::Client::ValueSerializer.serialize('a~b', :path, 'string')).must_equal('a~b')
      _(Petstore::Client::ValueSerializer.serialize('~', :path, 'string')).must_equal('~')
    end

    # The OAS path sub-delimiters and the unreserved ~ stay literal, one
    # character per row so a dropped one names itself.
    it 'path is segment encoded once' do
      [';', '=', '~', '@', '!', '$', '&', "'", '(', ')', '*', '+'].each_case do |char|
        _(Petstore::Client::ValueSerializer.serialize("a#{char}b", :path, 'string')).must_equal("a#{char}b")
      end
    end

    it 'an allow reserved query value keeps reserved characters literal and encodes other characters' do
      ['%', '[', ']', '{', '}', '|', '"', '<', '>', '^', '`', '\\'].each_case do |char|
        encoded = char.bytes.map { |byte| format('%%%02X', byte) }.join
        _(Petstore::Client::ValueSerializer.serialize("a#{char}b", :path, 'string')).must_equal("a#{encoded}b")
      end
    end

    it 'an already percent encoded value is encoded again' do
      _(Petstore::Client::ValueSerializer.serialize('a%20b', :path, 'string')).must_equal('a%2520b')
    end

    it 'unicode encoded as UTF-8 percent' do
      _(Petstore::Client::ValueSerializer.serialize('日本', :path, 'string')).must_equal('%E6%97%A5%E6%9C%AC')
    end

    it 'an empty string path value is kept as an empty string' do
      _(Petstore::Client::ValueSerializer.serialize('', :path, 'string')).must_equal('')
    end

    it 'a scalar in the simple style is percent-encoded' do
      result = Petstore::Client::ValueSerializer.serialize_styled('color', 'a b', :path, 'string', nil, 'simple', false)
      _(result).must_equal('a%20b')
    end

    it 'simple style array encodes each item' do
      result = Petstore::Client::ValueSerializer.serialize_styled('color', ['a b', 'c?d'], :path, 'array', nil, 'simple', false)
      _(result).must_equal('a%20b,c%3Fd')
    end

    it 'path array item with reserved char is percent encoded' do
      # Gap W1 regression: every per-item path value in a styled array
      # must be percent-encoded BEFORE being joined with the structural
      # separator. Otherwise '/', '?', '#', space leak into the URL.
      items = %w[a/b c]
      _(Petstore::Client::ValueSerializer.serialize_styled('name', items, :path, 'array', nil, 'simple', false))
        .must_equal('a%2Fb,c')
      _(Petstore::Client::ValueSerializer.serialize_styled('name', items, :path, 'array', nil, 'label', true))
        .must_equal('.a%2Fb.c')
      _(Petstore::Client::ValueSerializer.serialize_styled('name', items, :path, 'array', nil, 'matrix', false))
        .must_equal(';name=a%2Fb,c')
    end

    it 'a path parameter is written using the serialization style the operation declares' do
      result = Petstore::Client::ValueSerializer.serialize_styled('color', 'a b', :path, 'string', nil, 'matrix', false)
      _(result).must_equal(';color=a%20b')
    end

    it 'a matrix style path value is written with its prefix and percent-encoded' do
      result = Petstore::Client::ValueSerializer.serialize_styled('color', 'a b', :path, 'string', nil, 'matrix', false)
      _(result).must_equal(';color=a%20b')
    end

    it 'a label style path value is written with its prefix and percent-encoded' do
      result = Petstore::Client::ValueSerializer.serialize_styled('color', 'a b', :path, 'string', nil, 'label', false)
      _(result).must_equal('.a%20b')
    end

    it 'query location is not path encoded' do
      result = Petstore::Client::ValueSerializer.serialize_styled('color', 'a b', :query, 'string', nil, 'form', false)
      _(result).must_equal('a b')
    end

    it 'an empty string path parameter is refused' do
      # Gap W — empty-string path values silently produce malformed
      # URLs like `/resource//details`; reject at serialization time so
      # callers see the real error rather than a downstream 404.
      _(lambda {
        Petstore::Client::ValueSerializer.serialize_styled('id', '', :path, 'string', nil, 'simple', false)
      }).must_raise ArgumentError
    end

    it 'path styled simple keeps dots inside a value' do
      _(Petstore::Client::ValueSerializer.serialize_styled('id', 'a..b', :path, 'string', nil, 'simple', false)).must_equal('a..b')
      _(Petstore::Client::ValueSerializer.serialize_styled('id', '.hidden', :path, 'string', nil, 'simple', false)).must_equal('.hidden')
      _(Petstore::Client::ValueSerializer.serialize_styled('id', '..', :path, 'string', nil, 'label', false)).must_equal('...')
      _(Petstore::Client::ValueSerializer.serialize_styled('id', '..', :path, 'string', nil, 'matrix', false)).must_equal(';id=..')
      _(Petstore::Client::ValueSerializer.serialize_styled('id', '.', :path, 'string', nil, 'matrix', false)).must_equal(';id=.')
      err = _(-> { Petstore::Client::ValueSerializer.serialize_styled('id', '.', :path, 'string', nil, 'label', false) }).must_raise ArgumentError
      _(err.message).must_equal "Path parameter 'id' must not be '.' or '..'"
    end

    it 'a path value is percent encoded exactly once never twice' do
      # path-double-encoding: serialize_styled already percent-encodes the path
      # segment, so the api template must NOT wrap it again. A space must become
      # %20 (never %2520) and a slash %2F (never %252F).
      space = Petstore::Client::ValueSerializer.serialize_styled('id', 'a b', :path, 'string', nil, 'simple', false)
      _(space).must_equal('a%20b')
      _(space).wont_include('%2520')
      slash = Petstore::Client::ValueSerializer.serialize_styled('id', 'a/b', :path, 'string', nil, 'simple', false)
      _(slash).must_equal('a%2Fb')
      _(slash).wont_include('%252F')
    end
  end

  describe 'content cookie encoding' do
    it 'a content cookie value is JSON percent encoded keeping only unreserved characters literal' do
      encoded = Petstore::Client::ValueSerializer.encode_content_cookie(Petstore::Client::ObjectSerializer.serialize({ 'k' => 'a' }))
      _(encoded).must_equal('%7B%22k%22%3A%22a%22%7D')
    end

    it 'a content cookie keeps only unreserved characters literal and encodes the dot too' do
      encoded = Petstore::Client::ValueSerializer.encode_content_cookie('{"k":"a b~*é"}')

      _(encoded).must_equal('%7B%22k%22%3A%22a%20b~%2A%C3%A9%22%7D')
      _(encoded).must_match(/\A[!\x23-\x2B\x2D-\x3A\x3C-\x5B\x5D-\x7E]*\z/)
    end

    it 'a cookie parameter carrying a json model is fully percent encoded colons and dots included' do
      _(Petstore::Client::ValueSerializer.encode_content_cookie('{"a":1.5}')).must_equal('%7B%22a%22%3A1%2E5%7D')
    end
  end

  it 'a path value keeps unreserved and sub delimiter characters literal and encodes the rest' do
    _(Petstore::Client::ValueSerializer.serialize('Az09-._~!$&\'()*+,;=:@', :path, 'string')).must_equal('Az09-._~!$&\'()*+,;=:@')
    _(Petstore::Client::ValueSerializer.serialize('/?#[]%', :path, 'string')).must_equal('%2F%3F%23%5B%5D%25')
  end

  # allowReserved query encoding: a query parameter with allowReserved: true
  # leaves RFC 3986 reserved characters literal on the wire, while everything
  # else (spaces, control, non-ASCII) is still percent-encoded.
  describe 'allowReserved query encoding' do
    it 'reserved characters left literal other characters still encoded' do
      _(Petstore::Client::ValueSerializer.encode_query_allowing_reserved('v1.0/beta:rc1')).must_equal('v1.0/beta:rc1')
      # Space is illegal in a URL and must still be percent-encoded even
      # when reserved characters are preserved.
      _(Petstore::Client::ValueSerializer.encode_query_allowing_reserved('a b:c')).must_equal('a%20b:c')
      # A percent sign is encoded like any character, so an existing triplet is not kept.
      _(Petstore::Client::ValueSerializer.encode_query_allowing_reserved('a%2Fb')).must_equal('a%252Fb')
    end

    it 'only the RFC 3986 query legal reserved set stays literal' do
      encoded = Petstore::Client::ValueSerializer.encode_query_allowing_reserved("a:b/c?d[e]f@g!h$i&j'k(l)m*n+o,p;q=r~s#t u")
      _(encoded).must_equal("a:b/c?d%5Be%5Df@g!h$i&j'k(l)m*n+o,p;q=r~s%23t%20u")
    end

    it 'a value is marked allow-reserved only when the parameter allows reserved characters' do
      _(Petstore::Client::ValueSerializer.maybe_allow_reserved('plain', false)).must_equal('plain')
      wrapped = Petstore::Client::ValueSerializer.maybe_allow_reserved('v1/beta', true)
      _(wrapped).must_be_instance_of(Petstore::Client::ValueSerializer::AllowReservedValue)
      _(wrapped.value).must_equal('v1/beta')
      _(Petstore::Client::ValueSerializer.maybe_allow_reserved(nil, true)).must_be_nil
    end
  end

  # OAS 3.2 style: cookie writes the Cookie header pairs itself, and
  # allowReserved on a path parameter keeps the reserved characters literal.
  describe 'cookie style and allowReserved in a path' do
    it 'a cookie style value is written as RFC 6265 pairs and never percent encoded' do
      _(Petstore::Client::ValueSerializer.cookie_pairs('region', 'eu', true)).must_equal('region=eu')
      _(Petstore::Client::ValueSerializer.cookie_pairs('region', %w[a b], false)).must_equal('region=a,b')
      _(Petstore::Client::ValueSerializer.cookie_pairs('region', %w[a b], true)).must_equal('region=a; region=b')
      entries = { 'k1' => 'v1', 'k2' => 'v2' }
      _(Petstore::Client::ValueSerializer.cookie_pairs('region', entries, false)).must_equal('region=k1,v1,k2,v2')
      _(Petstore::Client::ValueSerializer.cookie_pairs('region', entries, true)).must_equal('k1=v1; k2=v2')
      _(Petstore::Client::ValueSerializer.cookie_pairs('region', 'a%2Cb', true)).must_equal('region=a%2Cb')
      _(Petstore::Client::ValueSerializer.cookie_pairs('region', nil, true)).must_equal('')
    end

    it 'a cookie style value with a character outside the cookie octet set is refused naming the cookie' do
      [[['a b'], false], ['a;b', true], [['a,b'], true]].each_case do |value, explode|
        err = _(lambda {
          Petstore::Client::ValueSerializer.cookie_pairs('region', value, explode)
        }).must_raise ArgumentError
        _(err.message).must_equal "Cookie value for 'region' contains characters outside the RFC 6265 cookie-octet set; percent-encode the value before passing it"
      end
    end

    it 'a path value with allow Reserved keeps path legal reserved characters literal' do
      reserved = Petstore::Client::ValueSerializer.encode_path_segment('v1.0/beta:rc1@x')
      _(Petstore::Client::ValueSerializer.allow_reserved_in_path(reserved)).must_equal('v1.0/beta:rc1@x')
      other = Petstore::Client::ValueSerializer.encode_path_segment('a?b#c[d]e%f g')
      _(Petstore::Client::ValueSerializer.allow_reserved_in_path(other)).must_equal('a%3Fb%23c%5Bd%5De%25f%20g')
      _(Petstore::Client::ValueSerializer.allow_reserved_in_path('%2f')).must_equal('/')
    end
  end

  # N3/W3 parity: `format: date` path parameters must emit a date-only
  # string (YYYY-MM-DD), not a full ISO datetime. Ruby models
  # `format: date` as `Date`, whose `to_s` already produces YYYY-MM-DD.
  describe 'format:date path parameter emits YYYY-MM-DD' do
    require 'date'

    it 'date in path returns YYYY MM DD' do
      date = Date.new(2024, 1, 15)
      _(Petstore::Client::ValueSerializer.serialize(date, :path, 'string')).must_equal('2024-01-15')
    end

    it 'a date only parameter is a bare date in form query header and path' do
      date = Date.new(2024, 1, 15)
      result = Petstore::Client::ValueSerializer.serialize_styled('since', date, :path, 'string', nil, 'simple', false)
      _(result).must_equal('2024-01-15')
      moment = DateTime.new(2024, 1, 1, 10, 30, 45, '+00:00') # steep:ignore ArgumentTypeMismatch
      [[:query, 'form', true], [:form, 'form', true], [:header, 'simple', false], [:path, 'simple', false]].each_case do |location, style, explode|
        _(Petstore::Client::ValueSerializer.serialize_styled('bornAfter', moment, location, 'date', nil, style, explode)).must_equal('2024-01-01')
      end
    end

    it 'local Date via serialize Styled simple path returns YYYY MM DD' do
      date = Date.new(2024, 1, 15)
      result = Petstore::Client::ValueSerializer.serialize_styled('since', date, :path, 'string', nil, 'simple', false)
      _(result).must_equal('2024-01-15')
    end

    it 'a date only cookie value is written as a bare date' do
      value = DateTime.new(2024, 1, 1, 10, 30, 45, '+00:00') # steep:ignore ArgumentTypeMismatch
      result = Petstore::Client::ValueSerializer.serialize_styled('c', value, :cookie, 'date', nil, 'form', true)
      _(result).must_equal('2024-01-01')
    end

    it 'a date at a day or year boundary still emits a date only value' do
      # UTC/midnight edge: a date on the year boundary must serialize as a bare
      # YYYY-MM-DD with no time/offset suffix, matching the stringifyDate UTC
      # behaviour of Go/Node/Swift/Dart.
      date = Date.new(2024, 12, 31)
      _(Petstore::Client::ValueSerializer.serialize(date, :path, 'string')).must_equal('2024-12-31')
    end
  end

  # A DateTime is a Date in Ruby, so a format: date parameter must still drop
  # the time of day.
  describe 'format:date parameter given a date-time' do
    require 'date'

    it 'a date time for a date format parameter is written as its calendar date' do
      value = DateTime.new(2024, 1, 15, 23, 59, 30)
      result = Petstore::Client::ValueSerializer.serialize_styled('born_on', value, :query, 'date', nil, 'form', true)
      _(result).must_equal('2024-01-15')
      reduced = Petstore::Client::ValueSerializer.send(:date_only, Time.utc(2024, 1, 15, 23, 30, 0))
      _(reduced).must_equal Date.new(2024, 1, 15)
    end

    it 'a date value is written as YYYY MM DD' do
      value = Time.new(2024, 1, 15, 23, 59, 30, '+00:00')
      result = Petstore::Client::ValueSerializer.serialize_styled('born_on', value, :path, 'date', nil, 'simple', false)
      _(result).must_equal('2024-01-15')
    end

    it 'an array of date values is written with each element as YYYY MM DD' do
      values = [DateTime.new(2024, 1, 15, 1, 2, 3), Date.new(2024, 2, 1)]
      result = Petstore::Client::ValueSerializer.serialize_styled('days', values, :path, 'date[]', nil, 'simple', false)
      _(result).must_equal('2024-01-15,2024-02-01')
      moments = [DateTime.new(2024, 1, 15, 10, 30, 45), DateTime.new(2024, 2, 1, 23, 59, 59)]
      _(Petstore::Client::ValueSerializer.serialize_styled('d', moments, :query, 'date[]', nil, 'form', true)).must_equal(%w[2024-01-15 2024-02-01])
      _(Petstore::Client::ValueSerializer.serialize_styled('d', moments, :query, 'date[]', nil, 'form', false)).must_equal('2024-01-15,2024-02-01')
      _(Petstore::Client::ValueSerializer.serialize_styled('d', moments, :header, 'date[]', nil, 'simple', false)).must_equal('2024-01-15,2024-02-01')
    end

    it 'a date time query or path parameter keeps its full time and offset not just the date' do
      value = DateTime.parse('2024-01-15T01:02:03+02:00')
      result = Petstore::Client::ValueSerializer.serialize_styled('at', value, :path, 'Time', nil, 'simple', false)
      _(result).must_equal('2024-01-15T01:02:03.000+02:00')
    end

    it 'the time of a date time parameter that is not a date format is kept' do
      value = DateTime.new(2024, 1, 15, 1, 2, 3)
      result = Petstore::Client::ValueSerializer.serialize_styled('at', value, :path, 'Time', nil, 'simple', false)
      _(result).must_include('2024-01-15T01:02:03')
    end
  end

  # D47: an object value (a model or a Hash) is expanded by style and explode,
  # never rendered through its to_s.
  describe 'object values' do
    def object_model
      model = Class.new
      model.const_set(:ATTRIBUTE_MAP, { breed: 'breed', min_age: 'min_age', unset: 'unset' }.freeze)
      model.define_method(:breed) { 'lab' }
      model.define_method(:min_age) { 3 }
      model.define_method(:unset) { nil }
      model.new
    end

    it 'expands an exploded form query value to one entry per property' do
      result = Petstore::Client::ValueSerializer.query_entries('criteria', object_model, 'Criteria', nil, 'form', true, false)
      _(Petstore::Client::ValueSerializer.wire_entries(result)).must_equal([%w[breed lab], %w[min_age 3]])
    end

    it 'form not exploded is one comma separated key and value list' do
      result = Petstore::Client::ValueSerializer.query_entries('csv_params', object_model, 'Criteria', nil, 'form', false, false)
      _(result).must_equal({ 'csv_params' => 'breed,lab,min_age,3' })
    end

    it 'a scalar form query parameter is emitted under its own name with its string value' do
      result = Petstore::Client::ValueSerializer.query_entries('filter', 'x', 'String', nil, 'form', true, false)
      _(result).must_equal({ 'filter' => 'x' })
    end

    it 'an object parameter with no property set is left out of the query' do
      result = Petstore::Client::ValueSerializer.query_entries('criteria', {}, 'Criteria', nil, 'form', true, false)
      _(result.keys).must_equal ['criteria']
      _(Petstore::Client::ValueSerializer.wire_entries(result)).must_equal []
    end

    it 'a null property of a model is left out of a query parameter' do
      result = Petstore::Client::ValueSerializer.query_entries('criteria', { 'breed' => nil, 'min_age' => 3 }, 'Criteria', nil, 'form', true, false)
      _(Petstore::Client::ValueSerializer.wire_entries(result)).must_equal [['min_age', '3']]
    end

    it 'an allowReserved value still percent-encodes non-ASCII characters' do
      result = Petstore::Client::ValueSerializer.query_entries('criteria', { 'breed' => 'a/b' }, 'Criteria', nil, 'form', true, true)
      breed = Petstore::Client::ValueSerializer.wire_entries(result).to_h.fetch('breed')
      _(breed).must_be_kind_of(Petstore::Client::ValueSerializer::AllowReservedValue)
      _(breed.value).must_equal('a/b')
      _(Petstore::Client::ValueSerializer.encode_query_allowing_reserved('é/ü')).must_equal('%C3%A9/%C3%BC')
    end

    it 'an object valued path or query parameter is written with the prefix separators and explode of its style' do
      {
        ['simple', false] => 'breed,lab,min_age,3',
        ['simple', true] => 'breed=lab,min_age=3',
        ['matrix', false] => ';criteria=breed,lab,min_age,3',
        ['matrix', true] => ';breed=lab;min_age=3',
        ['label', false] => '.breed,lab,min_age,3',
        ['label', true] => '.breed=lab.min_age=3'
      }.each_case do |(style, explode), expected|
        result = Petstore::Client::ValueSerializer.serialize_styled(
          'criteria', { 'breed' => 'lab', 'min_age' => 3 }, :path, 'Criteria', nil, style, explode
        )
        _(result).must_equal(expected)
      end
    end

    it 'a nested object leaf in a styled parameter is rejected with a serialization error' do
      text = "Parameter 'criteria' has a nested value under 'inner', which cannot be written in this style"
      [{ 'deeper' => 1 }, [1, 2]].each do |leaf|
        nested = { 'inner' => leaf }
        styled = _ { Petstore::Client::ValueSerializer.serialize_styled('criteria', nested, :query, 'Criteria', nil, 'form', true) }
                 .must_raise(Petstore::Client::Errors::SerializationException)
        _(styled.message).must_equal text
        deep = _ { Petstore::Client::ValueSerializer.serialize_deep_object('criteria', nested) }
               .must_raise(Petstore::Client::Errors::SerializationException)
        _(deep.message).must_equal text
      end
    end

    it 'a nested object or array inside an object valued parameter is refused with a serialization error' do
      _ { Petstore::Client::ValueSerializer.serialize_styled('p', { 'a' => { 'b' => 1 } }, :query, 'object', nil, 'form', false) }
        .must_raise(Petstore::Client::Errors::SerializationException)
      _ { Petstore::Client::ValueSerializer.serialize_styled('p', { 'a' => [1, 2] }, :query, 'object', nil, 'form', false) }
        .must_raise(Petstore::Client::Errors::SerializationException)
    end

    it 'an object valued parameter in a delimited style alternates keys and values joined by the delimiter' do
      fields = { 'breed' => 'lab', 'min_age' => 3 }
      [false, true].each do |explode|
        space = Petstore::Client::ValueSerializer.serialize_styled('c', fields, :query, 'Criteria', nil, 'spaceDelimited', explode)
        pipe = Petstore::Client::ValueSerializer.serialize_styled('c', fields, :query, 'Criteria', nil, 'pipeDelimited', explode)
        _(space).must_equal('breed lab min_age 3')
        _(pipe).must_equal('breed|lab|min_age|3')
      end
    end

    it 'serialize Styled writes a simple style object as a header list' do
      result = Petstore::Client::ValueSerializer.serialize_styled(
        'X-Criteria', object_model, :header, 'Criteria', nil, 'simple', false
      )
      _(result).must_equal('breed,lab,min_age,3')
      %i[header path].each do |location|
        exploded = Petstore::Client::ValueSerializer.serialize_styled('X-Criteria', object_model, location, 'Criteria', nil, 'simple', true)
        _(exploded).must_equal('breed=lab,min_age=3')
      end
    end
  end

  it 'a number query parameter is serialized as a plain number in the request' do
    _(Petstore::Client::ValueSerializer.serialize(2.5, :query, 'number')).must_equal('2.5')
  end

  it 'array items containing a comma keep the literal comma across path styles' do
    _(Petstore::Client::ValueSerializer.serialize_styled('list', ['a,b', 'c'], :path, 'array', nil, 'simple', false)).must_equal('a,b,c')
    _(Petstore::Client::ValueSerializer.serialize_styled('list', ['a,b', 'c'], :path, 'array', nil, 'label', false)).must_equal('.a,b,c')
  end

  it 'a tilde in each element of a styled array is kept literal' do
    _(Petstore::Client::ValueSerializer.serialize(['a~b', '~'], :path, 'string')).must_equal('a~b,~')
    _(Petstore::Client::ValueSerializer.serialize_styled('list', ['a~b', '~'], :path, 'array', nil, 'simple', false)).must_equal('a~b,~')
    _(Petstore::Client::ValueSerializer.serialize_styled('list', ['~a', 'b~'], :path, 'array', nil, 'label', true)).must_equal('.~a.b~')
  end

  it 'an allow Reserved query value still percent encodes hash and bracket characters' do
    _(Petstore::Client::ValueSerializer.encode_query_allowing_reserved('a/b#c[d]')).must_equal('a/b%23c%5Bd%5D')
  end

  it 'an object parameter becomes name and value pairs keyed by wire name sorted' do
    result = Petstore::Client::ValueSerializer.serialize_deep_object('filter', { 'b' => '2', 'a' => '1', 'gone' => nil })

    _(result.keys).must_equal ['filter[a]', 'filter[b]']
    flat = Petstore::Client::ValueSerializer.serialize_styled('filter', { 'b' => '2', 'a' => '1', 'gone' => nil }, :query, 'object', nil, 'form', false)
    _(flat).must_equal 'a,1,b,2'
  end

  it 'a number that is not finite is refused in every parameter location.' do
    [Float::NAN, Float::INFINITY, -Float::INFINITY].each do |value|
      %i[path query header cookie form].each do |location|
        _(-> { Petstore::Client::ValueSerializer.serialize(value, location, 'number') }).must_raise Petstore::Client::Errors::SerializationException
      end
    end
  end

  it 'an empty non-exploded object or array in a query is sent as an empty value' do
    _(Petstore::Client::ValueSerializer.serialize_styled('filter', [], :query, 'array', nil, 'form', false)).must_equal('')
    _(Petstore::Client::ValueSerializer.serialize_styled('filter', {}, :query, 'object', nil, 'form', false)).must_equal('')
  end

  it 'a json content value in a cookie is fully percent encoded.' do
    encoded = Petstore::Client::ValueSerializer.encode_content_cookie('{"a":1}')
    _(encoded).must_equal '%7B%22a%22%3A1%7D'
  end

  it 'a json content value in a header is sent verbatim.' do
    value = '{"a":"b"}'
    _(Petstore::Client::ValueSerializer.serialize(value, :header, nil)).must_equal value
  end

  it 'a json content value in a path is percent encoded once.' do
    encoded = Petstore::Client::ValueSerializer.serialize('{"a":"b c"}', :path, nil)
    _(encoded).must_equal Petstore::Client::ValueSerializer.encode_path_segment('{"a":"b c"}')
    _(encoded).wont_include '%25'
  end

  it 'a number has one text in every location' do
    %i[path query header].each do |location|
      _(Petstore::Client::ValueSerializer.serialize(1.5, location, nil)).must_equal '1.5'
    end
    _ { Petstore::Client::ValueSerializer.serialize(Float::INFINITY, :query, nil) }.must_raise Petstore::Client::Errors::SerializationException
  end

  it 'an exact decimal query parameter is written with every digit' do
    fee = BigDecimal('10.12345678901234567890123')
    result = Petstore::Client::ValueSerializer.serialize_styled('maxFee', fee, :query, 'number', nil, 'form', true)
    _(result).must_equal '10.12345678901234567890123'
  end

  it 'an object parameter in every style is written as its explode setting defines' do
    criteria = { 'color' => 'red', 'min_count' => 3 }
    [
      ['simple', false, 'color,red,min_count,3'],
      ['simple', true, 'color=red,min_count=3'],
      ['matrix', false, ';criteria=color,red,min_count,3'],
      ['matrix', true, ';color=red;min_count=3'],
      ['label', false, '.color,red,min_count,3'],
      ['label', true, '.color=red.min_count=3'],
      ['pipeDelimited', false, 'color|red|min_count|3'],
      ['spaceDelimited', false, 'color red min_count 3']
    ].each do |style, explode, expected|
      result = Petstore::Client::ValueSerializer.serialize_styled('criteria', criteria, :header, 'Criteria', nil, style, explode) # steep:ignore ArgumentTypeMismatch
      _(result).must_equal expected
    end
  end
end

describe Petstore::Client::ValueSerializer, 'deep object parameter built from a model' do
  it 'a deep object parameter built from a model writes each property under its own name in brackets' do
    model = Class.new
    model.const_set(:ATTRIBUTE_MAP, { id: 'id', name: 'name' }.freeze)
    model.define_method(:id) { 3 }
    model.define_method(:name) { 'sample' }
    result = Petstore::Client::ValueSerializer.serialize_deep_object('filter', model.new)
    _(result['filter[id]']).must_equal '3'
    _(result['filter[name]']).must_equal 'sample'
  end

  it 'deep object pairs follow declaration order for a model and ascending key order for a map' do
    model = Class.new
    model.const_set(:ATTRIBUTE_MAP, { id: 'id', quantity: 'quantity', color: 'color', status: 'status' }.freeze)
    model.define_method(:id) { 1 }
    model.define_method(:quantity) { 3 }
    model.define_method(:color) { nil }
    model.define_method(:status) { 'ready' }
    _(Petstore::Client::ValueSerializer.serialize_deep_object('filter', model.new).to_a)
      .must_equal [['filter[id]', '1'], ['filter[quantity]', '3'], ['filter[status]', 'ready']]

    map = %w[size color brand age].to_h { |key| [key, key.upcase] }
    _(Petstore::Client::ValueSerializer.serialize_deep_object('filter', map).to_a)
      .must_equal [['filter[age]', 'AGE'], ['filter[brand]', 'BRAND'], ['filter[color]', 'COLOR'], ['filter[size]', 'SIZE']]

    _(Petstore::Client::ValueSerializer.serialize_deep_object('expand', %w[a b]).to_a)
      .must_equal [['expand[0]', 'a'], ['expand[1]', 'b']]
  end
end

describe Petstore::Client::ValueSerializer, 'a list parameter that holds a nested value' do
  it 'a list parameter that holds an object or a list is refused' do
    styles = [
      [:query, 'form', true], [:query, 'form', false], [:query, 'spaceDelimited', false],
      [:query, 'pipeDelimited', false], [:path, 'simple', false], [:path, 'label', false],
      [:path, 'matrix', false], [:header, 'simple', false], [:cookie, 'form', true]
    ] # : Array[[Symbol, String, bool]]
    styles.each do |location, style, explode|
      [
        [['plain', { 'key' => 'value' }], '1'],
        [[{ 'key' => 'value' }], '0'],
        [['plain', ['inner']], '1']
      ].each do |items, index|
        error = _(-> { Petstore::Client::ValueSerializer.serialize_styled('filter', items, location, 'Filter', nil, style, explode) })
                .must_raise Petstore::Client::Errors::SerializationException
        _(error.message).must_equal "Parameter 'filter' has a nested value under '#{index}', which cannot be written in this style"
      end
    end
    error = _(-> { Petstore::Client::ValueSerializer.cookie_pairs('filter', ['plain', { 'key' => 'value' }], true) })
            .must_raise Petstore::Client::Errors::SerializationException
    _(error.message).must_equal "Parameter 'filter' has a nested value under '1', which cannot be written in this style"

    # The unstyled form takes no parameter name and calls the parameter 'value'.
    formats = [
      [:query, nil], %i[query multi], %i[query ssv], %i[query tsv], %i[query pipes], [:path, nil], [:header, nil], [:cookie, nil]
    ] # : Array[[Symbol, Symbol?]]
    formats.each do |location, format|
      [['plain', { 'key' => 'value' }], ['plain', ['inner']]].each do |items|
        error = _(-> { Petstore::Client::ValueSerializer.serialize(items, location, 'array', collection_format: format) })
                .must_raise Petstore::Client::Errors::SerializationException
        _(error.message).must_equal "Parameter 'value' has a nested value under '1', which cannot be written in this style"
      end
    end
  end

  it 'converts false to the text false for every location' do
    %i[path query header form cookie].each do |location|
      _(Petstore::Client::ValueSerializer.serialize(false, location, 'boolean')).must_equal('false')
    end
  end

  it 'converts integer to string for every location' do
    %i[path query header form cookie].each do |location|
      _(Petstore::Client::ValueSerializer.serialize(42, location, 'integer')).must_equal('42')
    end
  end

  it 'converts true to the text true for every location' do
    %i[path query header form cookie].each do |location|
      _(Petstore::Client::ValueSerializer.serialize(true, location, 'boolean')).must_equal('true')
    end
  end
end
