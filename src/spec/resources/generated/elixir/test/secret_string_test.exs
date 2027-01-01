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

  test "two secrets with the same value are equal" do
    assert SecretString.equal?(SecretString.new("abc"), SecretString.new("abc"))
    refute SecretString.equal?(SecretString.new("abc"), SecretString.new("abd"))
  end

  test "a secret is built from a plain string and equality compares the values" do
    assert SecretString.expose(SecretString.new("a")) == "a"
    assert SecretString.equal?(SecretString.new("a"), SecretString.new("a"))
    assert SecretString.new("a") == SecretString.new("a")
    assert :erlang.phash2(SecretString.new("a")) == :erlang.phash2(SecretString.new("a"))
    refute SecretString.equal?(SecretString.new("a"), SecretString.new("b"))
    refute SecretString.new("a") == SecretString.new("b")
  end

  test "the native serialisation of a secret never writes the value" do
    error =
      assert_raise Protocol.UndefinedError, fn ->
        Jason.encode!(%{secret: SecretString.new("hunter2")})
      end

    refute Exception.message(error) =~ "hunter2"
  end

  test "a secret string refuses a null value" do
    assert_raise ArgumentError, fn -> SecretString.new(nil) end
  end

  test "a copy of a secret keeps its value" do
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

    value = PetstoreClient.ObjectSerializer.deserialize(~s("abc"), "SecretString")
    assert SecretString.equal?(value, SecretString.new("abc"))
    assert PetstoreClient.ObjectSerializer.serialize(value) == ~s("abc")
  end
end
