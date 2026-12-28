defmodule PetstoreClientTest do
  use ExUnit.Case, async: true

  @tag bhv: "options940"
  test "the version constant is the version the default user agent names" do
    version = PetstoreClient.version()

    assert version =~ ~r/\A\d+\.\d+\.\d+/
    assert PetstoreClient.TransportOptions.new().user_agent =~ "/#{version} "
  end
end
