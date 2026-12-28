defmodule PetstoreClient.PageTest do
  use ExUnit.Case, async: true

  @tag bhv: "merged336"
  test "the text form of a page shows its item count and status and never its items or body" do
    result = %PetstoreClient.ApiResult{
      status_code: 200,
      data: ["secret-item", "other-item"],
      raw_body: ~s(["secret-item","other-item"])
    }

    page = %PetstoreClient.Page{
      items: ["secret-item", "other-item"],
      next_cursor: "c2",
      result: result
    }

    assert inspect(page) == "#PetstoreClient.Page<items: 2, status_code: 200>"
  end
end
