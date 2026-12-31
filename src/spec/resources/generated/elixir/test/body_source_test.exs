defmodule PetstoreClient.BodySourceTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.BodySource

  test "the internal multipart body factory is hidden from the public documentation" do
    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(BodySource)

    assert {_key, _, _, :hidden, _} = List.keyfind(docs, {:function, :multipart, 1}, 0)
    assert {_key, _, _, %{}, _} = List.keyfind(docs, {:function, :of, 1}, 0)
  end

  # Reading the copy uses up the caller's device, so nothing is left for the original to send.
  test "a copy of a single use body shares its one send" do
    path = Path.join(System.tmp_dir!(), "single-use-#{System.unique_integer([:positive])}.bin")
    File.write!(path, <<1>>)
    on_exit(fn -> File.rm(path) end)

    once = path |> File.open!([:read, :binary]) |> BodySource.once()
    copy = BodySource.with_filename(once, "a.bin")
    assert BodySource.single_use?(copy)

    {sent, _length} = BodySource.open(copy)
    assert Enum.join(sent) == <<1>>

    {left, _length} = BodySource.open(once)
    assert Enum.to_list(left) == []
  end
end
