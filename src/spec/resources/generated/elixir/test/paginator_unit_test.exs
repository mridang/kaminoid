defmodule PetstoreClient.PaginatorUnitTest do
  use ExUnit.Case, async: true

  test "a Link header on several lines is read whole and a rel next on the second line is followed" do
    test_pid = self()

    fetch = fn url ->
      send(test_pid, {:asked, url})

      links =
        if is_nil(url),
          do: %{"link" => [~s(</items?page=0>; rel="prev"), ~s(</items?page=2>; rel="next")]},
          else: %{}

      {:ok,
       %PetstoreClient.ApiResult{
         status_code: 200,
         data: [url || "first"],
         headers: PetstoreClient.ResponseHeaders.new(links)
       }}
    end

    pages = PetstoreClient.Paginator.of_link("http://localhost/items", fetch, & &1, "/items")

    assert pages |> PetstoreClient.Paginator.items() |> Enum.to_list() == [
             "first",
             "http://localhost/items?page=2"
           ]
  end

  test "an empty or blank next URL in the body ends the list after one request" do
    for next <- ["", "  "] do
      test_pid = self()

      fetch = fn url ->
        send(test_pid, {:asked, url})
        {:ok, %PetstoreClient.ApiResult{status_code: 200, data: ["i0"]}}
      end

      pages =
        PetstoreClient.Paginator.of_next_url(
          "http://localhost/items",
          fetch,
          & &1,
          fn _body -> next end,
          "/items"
        )

      assert pages |> PetstoreClient.Paginator.items() |> Enum.to_list() == ["i0"]
      assert_received {:asked, nil}
      refute_received {:asked, _}
    end
  end

  test "white space around a next link is trimmed, line breaks included" do
    test_pid = self()

    fetch = fn url ->
      send(test_pid, {:asked, url})
      {:ok, %PetstoreClient.ApiResult{status_code: 200, data: [url || "first"]}}
    end

    next = fn body -> if body == ["first"], do: " \r\n/items?page=2\n ", else: nil end

    pages =
      PetstoreClient.Paginator.of_next_url("http://localhost/items", fetch, & &1, next, "/items")

    assert pages |> PetstoreClient.Paginator.items() |> Enum.to_list() ==
             ["first", "http://localhost/items?page=2"]

    assert_received {:asked, nil}
    assert_received {:asked, "http://localhost/items?page=2"}
    refute_received {:asked, _}
  end

  test "the first rel parameter of a link counts even when it is empty" do
    fetch = fn url ->
      links =
        if is_nil(url), do: %{"link" => [~s(</items?page=2>; rel=""; rel="next")]}, else: %{}

      {:ok,
       %PetstoreClient.ApiResult{
         status_code: 200,
         data: [url || "first"],
         headers: PetstoreClient.ResponseHeaders.new(links)
       }}
    end

    pages = PetstoreClient.Paginator.of_link("http://localhost/items", fetch, & &1, "/items")

    assert pages |> PetstoreClient.Paginator.items() |> Enum.to_list() == ["first"]
  end

  test "the first rel parameter of a link decides its relation types even when it is empty" do
    target = "https://api.example.com/items?page=2"

    assert PetstoreClient.Paginator.next_target(~s(<#{target}>; rel=""; rel="next")) == nil
    assert PetstoreClient.Paginator.next_target(~s(<#{target}>; rel="prev"; rel="next")) == nil
    assert PetstoreClient.Paginator.next_target(~s(<#{target}>; rel="prev\tnext")) == target
  end

  test "the relations of a link are split on any white space" do
    fetch = fn url ->
      links =
        if is_nil(url), do: %{"link" => [~s(</items?page=2>; rel="prev\r\nnext")]}, else: %{}

      {:ok,
       %PetstoreClient.ApiResult{
         status_code: 200,
         data: [url || "first"],
         headers: PetstoreClient.ResponseHeaders.new(links)
       }}
    end

    pages = PetstoreClient.Paginator.of_link("http://localhost/items", fetch, & &1, "/items")

    assert pages |> PetstoreClient.Paginator.items() |> Enum.to_list() ==
             ["first", "http://localhost/items?page=2"]
  end
end
