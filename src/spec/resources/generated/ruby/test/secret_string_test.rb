# frozen_string_literal: true

require 'test_helper'
require 'petstore/client/secret_string'

describe Petstore::Client::SecretString do
  parallelize_me!

  # bhv: secretstring001
  it 'every default text form prints the placeholder and never the value' do
    secret = Petstore::Client::SecretString.new('hunter2')
    _(secret.to_s).must_equal '***'
    _(secret.to_s).must_equal '***'
    _(secret.inspect).wont_include 'hunter2'
    _([secret].inspect).wont_include 'hunter2'
    _(secret.to_json).must_equal '"***"'
  end

  # bhv: merged293
  it 'the native serialisation of a secret is refused so the value is never written.' do
    error = _(-> { Marshal.dump(Petstore::Client::SecretString.new('hunter2')) }).must_raise TypeError
    _(error.message).must_equal 'SecretString cannot be marshalled'
  end

  # bhv: secretstring002
  it 'only the accessor reveals the value' do
    _(Petstore::Client::SecretString.new('hunter2').expose).must_equal 'hunter2'
  end

  # bhv: secretstring003
  it 'a secret is built from a plain string and equality compares the values' do
    secret = Petstore::Client::SecretString
    _(secret.new('a')).must_equal secret.new('a')
    _(secret.new('a').hash).must_equal secret.new('a').hash
    _(secret.new('a')).wont_equal secret.new('b')
  end

  # bhv: secretstring003
  it 'a copy keeps the value' do
    secret = Petstore::Client::SecretString.new('hunter2')
    _(secret.dup.expose).must_equal 'hunter2'
    _(secret.clone.expose).must_equal 'hunter2'
  end

  # bhv: secretstring003
  it 'a null value is refused' do
    _ { Petstore::Client::SecretString.new(nil) }.must_raise TypeError # steep:ignore ArgumentTypeMismatch
  end

  # bhv: merged189
  it 'a secret held in a nested value prints as the placeholder at any depth' do
    secret = Petstore::Client::SecretString.new('hunter2')
    nested = { outer: [{ inner: secret }] }
    _(nested.inspect).wont_include 'hunter2'
    _(nested.inspect).must_include '***'
    _(nested.to_s).wont_include 'hunter2'
  end
end
