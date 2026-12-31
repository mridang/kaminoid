defmodule PetstoreClient.BodySourceTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.BodySource

  test "the internal multipart body factory is hidden from the public documentation" do
    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(BodySource)

    assert {_key, _, _, :hidden, _} = List.keyfind(docs, {:function, :multipart, 1}, 0)
    assert {_key, _, _, %{}, _} = List.keyfind(docs, {:function, :of, 1}, 0)
  end

  test "a copy of a single use body shares its one send" do
    path = Path.join(System.tmp_dir!(), "single-use-#{System.unique_integer([:positive])}.bin")
    File.write!(path, <<1>>)
    on_exit(fn -> File.rm(path) end)

    once = path |> File.open!([:read, :binary]) |> BodySource.once()
    copy = BodySource.with_filename(once, "a.bin")
    assert BodySource.single_use?(copy)

    {sent, _length} = BodySource.open(copy)
    assert Enum.join(sent) == <<1>>

    assert_raise RuntimeError, "A single use request body can be sent only once", fn ->
      BodySource.open(once)
    end
  end

  test "a single use request body refuses a second send with an invalid state error" do
    source = BodySource.once([<<1>>, <<2>>])

    {first, _length} = BodySource.open(source)
    assert Enum.join(first) == <<1, 2>>

    assert_raise RuntimeError, "A single use request body can be sent only once", fn ->
      BodySource.open(source)
    end
  end

  describe "language specifics" do
    test "a replayable body is opened as often as it is sent" do
      body = BodySource.of("abc")

      assert {"abc", 3} = BodySource.open(body)
      assert {"abc", 3} = BodySource.open(body)
    end
  end
end
