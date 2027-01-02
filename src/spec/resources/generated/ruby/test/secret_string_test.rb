# frozen_string_literal: true

require 'test_helper'
require 'petstore/client/secret_string'

describe Petstore::Client::SecretString do
  it 'every default text form prints the placeholder and never the value' do
    secret = Petstore::Client::SecretString.new('hunter2')
    _(secret.to_s).must_equal '***'
    _(secret.to_s).must_equal '***'
    _(secret.inspect).wont_include 'hunter2'
    _([secret].inspect).wont_include 'hunter2'
    _(secret.to_json).must_equal '"***"'
  end

  it 'the native serialisation of a secret never writes the value' do
    error = _(-> { Marshal.dump(Petstore::Client::SecretString.new('hunter2')) }).must_raise TypeError
    _(error.message).must_equal 'SecretString cannot be marshalled'
  end

  it 'only the accessor reveals the value' do
    _(Petstore::Client::SecretString.new('hunter2').expose).must_equal 'hunter2'
  end

  it 'a secret is built from a plain string and equality compares the values' do
    secret = Petstore::Client::SecretString
    _(secret.new('a')).must_equal secret.new('a')
    _(secret.new('a').hash).must_equal secret.new('a').hash
    _(secret.new('a')).wont_equal secret.new('b')
    _(secret.new('a').expose).must_equal 'a'
  end

  it 'two secrets with the same value are equal' do
    secret = Petstore::Client::SecretString
    _(secret.new('hunter2')).must_equal secret.new('hunter2')
    _(secret.new('hunter2').eql?(secret.new('hunter2'))).must_equal true
    _(secret.new('hunter2').hash).must_equal secret.new('hunter2').hash
    _(secret.new('hunter2')).wont_equal secret.new('other')
  end

  it 'a copy of a secret keeps its value' do
    secret = Petstore::Client::SecretString.new('hunter2')
    _(secret.dup.expose).must_equal 'hunter2'
    _(secret.clone.expose).must_equal 'hunter2'
  end

  it 'a secret string refuses a null value' do
    _ { Petstore::Client::SecretString.new(nil) }.must_raise TypeError # steep:ignore ArgumentTypeMismatch
  end

  it 'a secret held in a nested value prints as the placeholder at any depth' do
    secret = Petstore::Client::SecretString.new('hunter2')
    nested = { outer: [{ inner: secret }] }
    _(nested.inspect).wont_include 'hunter2'
    _(nested.inspect).must_include '***'
    _(nested.to_s).wont_include 'hunter2'
  end
end
