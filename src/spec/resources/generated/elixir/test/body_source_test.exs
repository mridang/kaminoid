defmodule PetstoreClient.BodySourceTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.BodySource

  @tag bhv: "langelixir121"
  test "the factory of a multipart body is not part of the documented surface" do
    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(BodySource)

    assert {_key, _, _, :hidden, _} = List.keyfind(docs, {:function, :multipart, 1}, 0)
    assert {_key, _, _, %{}, _} = List.keyfind(docs, {:function, :of, 1}, 0)
  end

  @tag bhv: "langelixir885"
  test "a single use body is opened once and a second send raises an error" do
    body = BodySource.once(["a", "b"])

    {stream, _length} = BodySource.open(body)
    assert Enum.to_list(stream) == ["a", "b"]

    assert_raise ArgumentError, ~r/already sent/, fn -> BodySource.open(body) end
  end

  @tag bhv: "langelixir886"
  test "a replayable body is opened as often as it is sent" do
    body = BodySource.of("abc")

    assert {"abc", 3} = BodySource.open(body)
    assert {"abc", 3} = BodySource.open(body)
  end
end
