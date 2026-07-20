defmodule DataSymphonyWeb.UploadLiveErrorsTest do
  @moduledoc """
  Guards CSV-5: structured upload error reporting acceptance criteria.

  1. Aggregated errors render in the LiveView with row/column context.
  2. Large error sets are summarized/paginated, not dumped wholesale.
  3. Clear empty/success state when parsing has no errors.
  """

  # async: false — the column-context test mutates the global `Limits` config,
  # which would otherwise race other suites that read the same config.
  use DataSymphonyWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias DataSymphony.Datasets.Limits

  # Mirrors the display cap in DataSymphonyWeb.UploadLive.
  @max_displayed_errors 10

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

  describe "criterion 1: aggregated errors render with row/column context" do
    test "a ragged row is reported with its row number", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      html = stage(view, "ragged.csv", "name,age\nalice,30\nbob\n")

      assert has_element?(view, "[id^='parse-'].ds-parse--error")
      assert html =~ "Row 3:"
      assert html =~ "expected 2"
    end

    test "an over-long cell is reported with row and column context", %{conn: conn} do
      put_limits(max_cell_length: 3)
      {:ok, view, _html} = live(conn, ~p"/")

      html = stage(view, "long.csv", "a,b\nalice,30\n")

      assert html =~ "Row 2, Col 1:"
      assert html =~ "maximum is 3"
    end

    test "aggregates every problem rather than stopping at the first", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      html = stage(view, "many.csv", "name,age\nbob\ncarol,1,2\n")

      assert html =~ "2 errors found"
      assert html =~ "Row 2:"
      assert html =~ "Row 3:"
    end
  end

  describe "criterion 2: large error sets are summarized, not dumped wholesale" do
    test "caps the displayed errors and summarizes the remainder", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      # A header of width 2 followed by 15 single-column rows yields 15 ragged
      # rows — more than the display cap.
      total = 15
      body = String.duplicate("x\n", total)
      html = stage(view, "flood.csv", "name,age\n" <> body)

      assert html =~ "#{total} errors found"

      rendered = html |> String.split("class=\"ds-error\"") |> length() |> Kernel.-(1)
      assert rendered == @max_displayed_errors

      assert html =~ "+ #{total - @max_displayed_errors} more not shown."
    end
  end

  describe "criterion 3: clear success state when parsing has no errors" do
    test "a well-formed CSV shows a no-errors state with the measured shape", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      html = stage(view, "clean.csv", "name,age\nalice,30\nbob,40\n")

      assert has_element?(view, "[id^='parse-'].ds-parse--ok")
      assert html =~ "No errors"
      assert html =~ "2 rows"
      assert html =~ "2 columns"

      refute has_element?(view, "[id^='parse-'].ds-parse--error")
    end
  end
end
