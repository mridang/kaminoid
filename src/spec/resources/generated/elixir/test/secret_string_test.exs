defmodule PetstoreClient.SecretStringTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.SecretString

  test "every default text form prints the placeholder and never the value" do
    value = SecretString.new("hunter2")

    assert to_string(value) == "***"
    refute inspect(value) =~ "hunter2"
    refute "#{value}" =~ "hunter2"
  end

  test "a secret held in a nested value prints as the placeholder at any depth." do
    inner = %{password: SecretString.new("hunter2")}
    outer = %{account: inner, accounts: [inner]}

    refute inspect(outer) =~ "hunter2"
    assert inspect(outer) =~ "***"
  end

  test "only the accessor reveals the value" do
    assert SecretString.expose(SecretString.new("hunter2")) == "hunter2"
  end

  test "a secret is built from a plain string and equality compares the values" do
    assert SecretString.equal?(SecretString.new("abc"), SecretString.new("abc"))
    refute SecretString.equal?(SecretString.new("abc"), SecretString.new("abd"))
  end

  test "a null value is refused" do
    assert_raise ArgumentError, fn -> SecretString.new(nil) end
  end

  test "a json string is read and written as a secret and equality compares the values" do
    value = PetstoreClient.ObjectSerializer.deserialize(~s("abc"), "SecretString")
    assert SecretString.equal?(value, SecretString.new("abc"))
    assert PetstoreClient.ObjectSerializer.serialize(value) == ~s("abc")
  end

  test "a copy keeps the value" do
    value = SecretString.new("abc")
    copy = value
    assert SecretString.equal?(copy, value)
    assert SecretString.expose(copy) == "abc"
  end

  test "the serializer writes the plain string and reads it back as a secret" do
    assert PetstoreClient.ObjectSerializer.sanitize_for_serialization(SecretString.new("abc")) ==
             "abc"

    assert %SecretString{} =
             PetstoreClient.ObjectSerializer.convert_to_type("abc", "SecretString")
  end
end
