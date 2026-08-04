defmodule DataSymphonyWeb.UploadLiveTruncationTest do
  @moduledoc """
  Guards: offer automatic CSV truncation to configured limits before
  ingestion.

  1. An over-limit upload offers an auto-limit-to-cap pop-up, not just a reject.
  2. The pop-up summarizes exactly what will be truncated before confirming.
  3. Truncation uses the configured `Datasets.Limits` caps as the sole source.
  4. Declining leaves the current reject behavior unchanged.
  """

  # async: false — these tests override the global `Limits` application env.
  use DataSymphonyWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias DataSymphony.BlobStorage
  alias DataSymphony.Datasets.Limits

  setup do
    saved = Application.get_env(:data_symphony, Limits)

    on_exit(fn ->
      if saved do
        Application.put_env(:data_symphony, Limits, saved)
      else
        Application.delete_env(:data_symphony, Limits)
      end
    end)

    :ok
  end

  defp put_limits(overrides) do
    base = Map.to_list(Limits.all())
    Application.put_env(:data_symphony, Limits, Keyword.merge(base, overrides))
  end

  defp stage(view, name, contents) do
    entry = %{name: name, content: contents, type: "text/csv"}
    file = file_input(view, "#upload-form", :dataset, [entry])
    render_upload(file, name)
    view |> form("#upload-form") |> render_submit()
  end

  defp blob_ref(html) do
    [ref] = Regex.run(~r{uploads/[^\s<"]+\.csv}, html)
    ref
  end

  describe "criterion 1: over-limit upload offers an auto-truncate pop-up" do
    test "a file exceeding a limit surfaces the confirmation modal", %{conn: conn} do
      put_limits(max_column_count: 2)
      {:ok, view, _html} = live(conn, ~p"/")

      stage(view, "wide.csv", "a,b,c\n1,2,3\n")

      assert has_element?(view, "#truncate-modal")
      assert has_element?(view, "#confirm-truncate")
    end

    test "a within-limits file shows no modal", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      stage(view, "ok.csv", "a,b\n1,2\n")

      refute has_element?(view, "#truncate-modal")
    end

    test "a shape error (ragged row) rejects without offering truncation", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      stage(view, "ragged.csv", "a,b\n1\n")

      refute has_element?(view, "#truncate-modal")
      assert has_element?(view, "[id^='parse-'].ds-parse--error")
    end
  end

  describe "criterion 2: the pop-up summarizes what will be truncated" do
    test "lists dropped columns, rows, and shortened cells", %{conn: conn} do
      put_limits(max_column_count: 2, max_row_count: 1, max_cell_length: 3)
      {:ok, view, _html} = live(conn, ~p"/")

      html = stage(view, "big.csv", "a,b,c\nhello,2,3\n9,9,9\n")

      assert html =~ "column(s) beyond"
      assert html =~ "row(s) beyond"
      assert html =~ "cell(s) longer than"
    end
  end

  describe "criterion 3: truncation uses the configured caps as the source of truth" do
    test "confirming trims the file to the caps and stages it clean", %{conn: conn} do
      put_limits(max_column_count: 2)
      {:ok, view, _html} = live(conn, ~p"/")

      stage(view, "wide.csv", "a,b,c\n1,2,3\n4,5,6\n")

      html = view |> element("#confirm-truncate") |> render_click()

      refute has_element?(view, "#truncate-modal")
      assert has_element?(view, "[id^='parse-'].ds-parse--ok")
      assert html =~ "2 columns"

      assert {:ok, "a,b\n1,2\n4,5\n"} = BlobStorage.get(blob_ref(html))
    end
  end

  describe "the upload ceiling gates the truncation zone" do
    test "a file over max_byte_size but under max_upload_size offers truncation", %{conn: conn} do
      # A byte-size overflow that stays under the hard ceiling is the truncation
      # zone: it passes preflight and surfaces the modal instead of being rejected.
      put_limits(max_byte_size: 8, max_upload_size: 104_857_600)
      {:ok, view, _html} = live(conn, ~p"/")

      stage(view, "big.csv", "a,b\nhello,world\n")

      assert has_element?(view, "#truncate-modal")
      assert has_element?(view, "#confirm-truncate")
    end

    test "a file over max_upload_size is rejected outright", %{conn: conn} do
      # A file above the hard ceiling is rejected at preflight, never reaching
      # the truncation flow.
      put_limits(max_upload_size: 8)
      {:ok, view, _html} = live(conn, ~p"/")

      entry = %{name: "huge.csv", content: "a,b\nhello,world\n", type: "text/csv"}
      file = file_input(view, "#upload-form", :dataset, [entry])

      assert {:error, [[_ref, :too_large]]} = render_upload(file, "huge.csv")
      refute has_element?(view, "#truncate-modal")
    end
  end

  describe "criterion 4: declining leaves the reject behavior unchanged" do
    test "cancelling closes the modal and keeps the errored original staged", %{conn: conn} do
      put_limits(max_column_count: 2)
      {:ok, view, _html} = live(conn, ~p"/")

      html = stage(view, "wide.csv", "a,b,c\n1,2,3\n")
      ref = blob_ref(html)

      view |> element("#cancel-truncate") |> render_click()

      refute has_element?(view, "#truncate-modal")
      assert has_element?(view, "[id^='parse-'].ds-parse--error")
      assert {:ok, "a,b,c\n1,2,3\n"} = BlobStorage.get(ref)
    end
  end
end
