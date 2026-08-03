defmodule DataSymphony.Datasets.DatasetParserTest do
  @moduledoc """
  Guards CSV-2: `DatasetParser.parse/1` acceptance criteria.

  1. Streams and validates row shape.
  2. Limits enforced during parsing.
  3. Returns aggregated, structured errors with row/column context.

  Also guards the CSV-6 truncation engine (`truncate/1`, `truncatable?/1`,
  `parse_string/1`), which reuses the same `Limits` caps as the single source of
  truth so an over-limit file can be trimmed to those caps and re-validated.
  """

  use ExUnit.Case, async: false

  alias DataSymphony.Datasets.{DatasetParser, Limits}

  setup do
    # Restore any Limits config we override so tests stay independent.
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

  defp write_csv(contents) do
    path = Path.join(System.tmp_dir!(), "ds_parser_#{System.unique_integer([:positive])}.csv")
    File.write!(path, contents)
    on_exit(fn -> File.rm_rf!(path) end)
    path
  end

  defp put_limits(overrides) do
    base = Map.to_list(Limits.all())
    Application.put_env(:data_symphony, Limits, Keyword.merge(base, overrides))
  end

  describe "criterion 1: streams and validates row shape" do
    test "returns normalized attrs for a well-formed CSV" do
      contents = "name,age\nalice,30\nbob,40\n"
      path = write_csv(contents)

      assert {:ok, attrs} = DatasetParser.parse(path)
      assert attrs.column_headers == ["name", "age"]
      assert attrs.row_count == 2
      assert attrs.column_count == 2
      assert attrs.byte_size == byte_size(contents)
    end

    test "skips blank lines, including a leading one, without reporting them" do
      path = write_csv("\nname,age\nalice,30\n\nbob,40\n")

      assert {:ok, attrs} = DatasetParser.parse(path)
      assert attrs.row_count == 2
    end

    test "honors quoted fields so embedded commas do not create ragged rows" do
      path = write_csv(~s(name,note\n"alice","hi, there"\n))

      assert {:ok, attrs} = DatasetParser.parse(path)
      assert attrs.column_count == 2
      assert attrs.row_count == 1
    end

    test "reports a ragged row with its line number and expected width" do
      path = write_csv("name,age\nalice,30\nbob\n")

      assert {:error, [error]} = DatasetParser.parse(path)
      assert error.type == :ragged_row
      assert error.row == 3
      assert error.message =~ "expected 2"
    end
  end

  describe "criterion 2: limits enforced during parsing" do
    test "rejects an upload over the byte-size limit" do
      put_limits(max_byte_size: 8)
      path = write_csv("name,age\nalice,30\nbob,40\n")

      assert {:error, errors} = DatasetParser.parse(path)
      assert Enum.any?(errors, &(&1.type == :byte_size_exceeded))
    end

    test "rejects an upload over the row-count limit" do
      put_limits(max_row_count: 1)
      path = write_csv("name\na\nb\nc\n")

      assert {:error, errors} = DatasetParser.parse(path)
      assert Enum.any?(errors, &(&1.type == :row_count_exceeded))
    end

    test "rejects a header over the column-count limit" do
      put_limits(max_column_count: 2)
      path = write_csv("a,b,c\n1,2,3\n")

      assert {:error, errors} = DatasetParser.parse(path)
      assert Enum.any?(errors, &(&1.type == :column_count_exceeded))
    end

    test "reports an over-long cell with row and column context" do
      put_limits(max_cell_length: 3)
      path = write_csv("a,b\nalice,30\n")

      assert {:error, [error]} = DatasetParser.parse(path)
      assert error.type == :cell_too_long
      assert error.row == 2
      assert error.column == 1
      assert error.message =~ "maximum is 3"
    end
  end

  describe "criterion 3: aggregated, structured errors" do
    test "collects every problem instead of failing on the first" do
      path = write_csv("name,age\nbob\ncarol,1,2\n")

      assert {:error, errors} = DatasetParser.parse(path)
      assert length(errors) == 2
      assert Enum.map(errors, & &1.row) == [2, 3]
      assert Enum.all?(errors, &(&1.type == :ragged_row))
    end

    test "every error carries the structured shape" do
      path = write_csv("name,age\nbob\n")

      assert {:error, [error]} = DatasetParser.parse(path)
      assert %{type: type, message: message, row: row, column: column} = error
      assert is_atom(type)
      assert is_binary(message)
      assert row == 2
      assert is_nil(column)
    end

    test "an empty file is reported as :empty_file" do
      path = write_csv("")

      assert {:error, [error]} = DatasetParser.parse(path)
      assert error.type == :empty_file
    end
  end

  describe "preview/2 streams the first N data rows" do
    test "drops the header and returns rows split into fields" do
      lines = ["name,age\n", "alice,30\n", "bob,40\n"]

      assert DatasetParser.preview(lines, 10) == [["alice", "30"], ["bob", "40"]]
    end

    test "caps the result at the requested limit" do
      lines = ["h\n", "a\n", "b\n", "c\n"]

      assert DatasetParser.preview(lines, 2) == [["a"], ["b"]]
    end

    test "skips blank lines, including a leading one" do
      lines = ["\n", "name,age\n", "alice,30\n", "\n", "bob,40\n"]

      assert DatasetParser.preview(lines, 10) == [["alice", "30"], ["bob", "40"]]
    end

    test "honors quoted fields so embedded commas stay in one cell" do
      lines = ["name,note\n", ~s("alice","hi, there"\n)]

      assert DatasetParser.preview(lines, 10) == [["alice", "hi, there"]]
    end

    test "pulls only enough lines to satisfy the limit" do
      lazy = Stream.map([:boom], fn _ -> raise "consumed past the limit" end)
      lines = Stream.concat(["h\n", "a\n", "b\n"], lazy)

      assert DatasetParser.preview(lines, 2) == [["a"], ["b"]]
    end
  end

  describe "CSV-6: truncatable?/1 classifies which errors truncation can fix" do
    test "is true when every error is a limit overflow" do
      put_limits(max_column_count: 1)
      {:error, errors} = DatasetParser.parse(write_csv("a,b\n1,2\n"))

      assert DatasetParser.truncatable?(errors)
    end

    test "is false when a shape error (ragged row) is present" do
      {:error, errors} = DatasetParser.parse(write_csv("a,b\nx\n"))

      refute DatasetParser.truncatable?(errors)
    end

    test "is false for an empty error list" do
      refute DatasetParser.truncatable?([])
    end
  end

  describe "CSV-6: truncate/1 rewrites a file to the configured caps" do
    test "drops columns beyond max_column_count from the header and every row" do
      put_limits(max_column_count: 2)

      {content, summary} = DatasetParser.truncate("a,b,c\n1,2,3\n4,5,6\n")

      assert content == "a,b\n1,2\n4,5\n"
      assert summary.dropped_columns == 1
      assert {:ok, attrs} = DatasetParser.parse_string(content)
      assert attrs.column_count == 2
      assert attrs.row_count == 2
    end

    test "drops data rows beyond max_row_count" do
      put_limits(max_row_count: 1)

      {content, summary} = DatasetParser.truncate("a,b\n1,2\n3,4\n")

      assert content == "a,b\n1,2\n"
      assert summary.dropped_rows == 1
      assert {:ok, attrs} = DatasetParser.parse_string(content)
      assert attrs.row_count == 1
    end

    test "shortens cells over max_cell_length without splitting a multibyte char" do
      put_limits(max_cell_length: 3)

      {content, summary} = DatasetParser.truncate("a,b\nééé,2\n")

      assert summary.truncated_cells == 1
      assert DatasetParser.preview(String.split(content, "\n"), 10) == [["é", "2"]]
      assert String.valid?(content)
      assert {:ok, _attrs} = DatasetParser.parse_string(content)
    end

    test "fits the byte cap by dropping whole trailing rows" do
      put_limits(
        max_byte_size: 10,
        max_row_count: 100,
        max_column_count: 10,
        max_cell_length: 100
      )

      {content, summary} = DatasetParser.truncate("a,b\n1,2\n3,4\n5,6\n")

      assert byte_size(content) <= 10
      assert summary.dropped_rows == 2
      assert {:ok, _attrs} = DatasetParser.parse_string(content)
    end

    test "re-quotes fields containing a comma when serializing" do
      put_limits(max_column_count: 2)

      {content, _summary} = DatasetParser.truncate(~s(a,b,c\n"x,y",2,3\n))

      assert content == ~s(a,b\n"x,y",2\n)
      assert DatasetParser.preview(String.split(content, "\n"), 10) == [["x,y", "2"]]
    end

    test "returns a zero summary for a within-limits file" do
      {content, summary} = DatasetParser.truncate("a,b\n1,2\n")

      assert content == "a,b\n1,2\n"
      assert summary.dropped_rows == 0
      assert summary.dropped_columns == 0
      assert summary.truncated_cells == 0
    end
  end

  describe "CSV-6: parse_string/1 validates in-memory content like parse/1" do
    test "returns the same attrs as parsing the file on disk" do
      contents = "name,age\nalice,30\nbob,40\n"

      assert DatasetParser.parse_string(contents) == DatasetParser.parse(write_csv(contents))
    end
  end
end
