defmodule DataSymphony.Datasets.DatasetParser do
  @moduledoc """
  Streaming reader and validator for uploaded CSV files.

  `parse/1` reads a CSV from disk one line at a time (never loading the whole
  file), validates row shape against the header, and enforces
  `DataSymphony.Datasets.Limits`. Rather than failing on the first bad row, it
  aggregates every problem into a list of structured errors carrying row and
  column context, so the upload UI (CSV-5) can surface them all at once.

  On success it returns a normalized `t:dataset_attrs/0` map — headers plus the
  measured row/column counts and byte size — ready to build a `Dataset`
  changeset. Writing the raw CSV to blob storage is handled separately (CSV-4);
  this module only reads and validates.

  For an over-limit file, `truncate/1` rewrites the CSV to the same
  `DataSymphony.Datasets.Limits` caps `parse/1` enforces — the single source of
  truth — so the upload UI can offer an opt-in auto-truncate-and-ingest flow
  (CSV-6) instead of only rejecting. `parse_string/1` validates the rewritten
  file in memory with the exact semantics of `parse/1`.

  Blank lines (including a leading blank line before the header) are skipped
  rather than reported, mirroring the client-side reference parser. A quoted
  field is parsed within a single physical line; a value with an embedded
  newline therefore reads as a ragged row and is reported as a structured
  error instead of crashing the parse.
  """

  alias DataSymphony.Datasets.Limits

  @typedoc "Normalized attributes for an accepted upload."
  @type dataset_attrs :: %{
          column_headers: [String.t()],
          row_count: non_neg_integer(),
          column_count: non_neg_integer(),
          byte_size: non_neg_integer()
        }

  @typedoc "Classification of a parse problem."
  @type error_type ::
          :empty_file
          | :byte_size_exceeded
          | :row_count_exceeded
          | :column_count_exceeded
          | :cell_too_long
          | :ragged_row

  @typedoc """
  A structured parse error. `row` is the 1-based line number in the file and
  `column` the 1-based column index; either is `nil` when not applicable.
  """
  @type error :: %{
          type: error_type(),
          message: String.t(),
          row: pos_integer() | nil,
          column: pos_integer() | nil
        }

  @typedoc "What a `truncate/1` pass removed, for user confirmation before ingest."
  @type truncation_summary :: %{
          dropped_rows: non_neg_integer(),
          dropped_columns: non_neg_integer(),
          truncated_cells: non_neg_integer(),
          original_byte_size: non_neg_integer(),
          new_byte_size: non_neg_integer()
        }

  # Error types that represent a limit overflow and can therefore be resolved by
  # truncating the file to the configured caps (CSV-6). Shape problems such as
  # `:ragged_row` and `:empty_file` are excluded — truncation cannot fix them.
  @truncatable_error_types [
    :byte_size_exceeded,
    :row_count_exceeded,
    :column_count_exceeded,
    :cell_too_long
  ]

  @doc """
  Streams and validates the CSV at `path`.

  Returns `{:ok, dataset_attrs}` when the file is well-formed and within limits,
  or `{:error, [error]}` with every problem found (aggregated, not fail-fast).
  """
  @spec parse(Path.t()) :: {:ok, dataset_attrs()} | {:error, [error(), ...]}
  def parse(path) when is_binary(path) do
    do_parse(File.stream!(path, [], :line))
  end

  @doc """
  Like `parse/1`, but validates CSV already held in memory as `content`.

  Used after `truncate/1` to confirm the rewritten file is within limits before
  it is ingested, sharing the exact validation semantics of `parse/1`.
  """
  @spec parse_string(binary()) :: {:ok, dataset_attrs()} | {:error, [error(), ...]}
  def parse_string(content) when is_binary(content) do
    content |> line_stream() |> do_parse()
  end

  defp do_parse(stream) do
    reduced = Enum.reduce_while(stream, initial_acc(), &reduce_line/2)
    finalize(reduced)
  end

  @doc """
  Returns `true` when every error in `errors` is a limit overflow that
  `truncate/1` can resolve, and there is at least one error.
  """
  @spec truncatable?([error()]) :: boolean()
  def truncatable?(errors) when is_list(errors) do
    errors != [] and Enum.all?(errors, &(&1.type in @truncatable_error_types))
  end

  @doc """
  Rewrites `content` so it satisfies every `DataSymphony.Datasets.Limits` cap,
  using those caps as the single source of truth (CSV-6).

  Columns beyond `max_column_count` are dropped, data rows beyond `max_row_count`
  are dropped, any cell longer than `max_cell_length` bytes is shortened on a
  UTF-8 boundary, and — last — whole trailing rows are dropped until the file is
  within `max_byte_size`, so the result never splits a row or a multibyte
  character mid-stream. Returns the rewritten CSV plus a `t:truncation_summary/0`
  describing exactly what was removed, for confirmation before ingest.
  """
  @spec truncate(binary()) :: {binary(), truncation_summary()}
  def truncate(content) when is_binary(content) do
    limits = Limits.all()
    original_byte_size = byte_size(content)

    lines =
      content
      |> String.split("\n")
      |> Enum.map(&strip_eol/1)
      |> Enum.reject(&(String.trim(&1) == ""))

    case lines do
      [] ->
        {content, empty_truncation_summary(original_byte_size)}

      [header_line | data_lines] ->
        do_truncate(header_line, data_lines, limits, original_byte_size)
    end
  end

  @doc """
  Reads the first `limit` data rows from a stream of raw CSV `lines`.

  Reuses the same blank-line handling and quote-aware field splitting as
  `parse/1`, so a preview mirrors how the file was validated. The first
  non-blank line is the header and is dropped; up to `limit` subsequent
  non-blank lines are returned, each split into a list of field strings.

  Consumption is lazy: only enough lines to satisfy `limit` are pulled from
  `lines`, so previewing a large file never materializes the whole thing.
  """
  @spec preview(Enumerable.t(), non_neg_integer()) :: [[String.t()]]
  def preview(lines, limit) when is_integer(limit) and limit >= 0 do
    lines
    |> Stream.map(&strip_eol/1)
    |> Stream.reject(&(String.trim(&1) == ""))
    |> Stream.drop(1)
    |> Stream.map(&split_fields/1)
    |> Enum.take(limit)
  end

  defp initial_acc do
    %{
      limits: Limits.all(),
      headers: nil,
      column_count: nil,
      row_count: 0,
      byte_size: 0,
      line: 0,
      errors: []
    }
  end

  defp reduce_line(raw, acc) do
    acc = %{acc | line: acc.line + 1, byte_size: acc.byte_size + byte_size(raw)}

    with {:ok, acc} <- enforce_byte_limit(acc),
         {:ok, acc} <- classify(acc, strip_eol(raw)) do
      {:cont, acc}
    end
  end

  defp enforce_byte_limit(acc) do
    if acc.byte_size > acc.limits.max_byte_size do
      {:halt, add_error(acc, byte_error(acc))}
    else
      {:ok, acc}
    end
  end

  defp classify(acc, line) do
    cond do
      String.trim(line) == "" -> {:ok, acc}
      is_nil(acc.headers) -> {:ok, set_header(acc, split_fields(line))}
      true -> validate_row(acc, split_fields(line))
    end
  end

  defp set_header(acc, fields) do
    acc = %{acc | headers: fields, column_count: length(fields)}
    acc = maybe_column_count_error(acc, length(fields))
    check_cells(acc, fields)
  end

  # Runs every per-row check in a single conditional. Returns `{:halt, acc}` for
  # the hard row-count limit (which stops the stream) and `{:ok, acc}` — with any
  # shape or cell errors accumulated — for everything else.
  defp validate_row(acc, fields) do
    acc = %{acc | row_count: acc.row_count + 1}

    cond do
      acc.row_count > acc.limits.max_row_count ->
        {:halt, add_error(acc, row_count_error(acc))}

      length(fields) != acc.column_count ->
        {:ok, add_error(acc, ragged_row_error(acc, length(fields)))}

      true ->
        {:ok, check_cells(acc, fields)}
    end
  end

  defp maybe_column_count_error(acc, count) do
    if count > acc.limits.max_column_count do
      add_error(acc, column_count_error(acc, count))
    else
      acc
    end
  end

  defp check_cells(acc, fields) do
    indexed = Enum.with_index(fields, 1)
    max = acc.limits.max_cell_length
    Enum.reduce(indexed, acc, &check_cell(&1, &2, max))
  end

  defp check_cell({cell, column}, acc, max) do
    size = byte_size(cell)

    if size > max do
      add_error(acc, cell_error(acc.line, column, size, max))
    else
      acc
    end
  end

  defp finalize(acc) do
    cond do
      acc.errors != [] -> {:error, Enum.reverse(acc.errors)}
      is_nil(acc.headers) -> {:error, [empty_file_error()]}
      true -> {:ok, to_attrs(acc)}
    end
  end

  defp to_attrs(acc) do
    %{
      column_headers: acc.headers,
      row_count: acc.row_count,
      column_count: acc.column_count,
      byte_size: acc.byte_size
    }
  end

  defp add_error(acc, error), do: %{acc | errors: [error | acc.errors]}

  defp empty_file_error do
    %{
      type: :empty_file,
      message: "the file is empty or has no header row",
      row: nil,
      column: nil
    }
  end

  defp byte_error(acc) do
    %{
      type: :byte_size_exceeded,
      message: "upload exceeds the maximum size of #{acc.limits.max_byte_size} bytes",
      row: nil,
      column: nil
    }
  end

  defp row_count_error(acc) do
    %{
      type: :row_count_exceeded,
      message: "dataset exceeds the maximum of #{acc.limits.max_row_count} rows",
      row: nil,
      column: nil
    }
  end

  defp column_count_error(acc, count) do
    %{
      type: :column_count_exceeded,
      message: "header has #{count} columns; the maximum is #{acc.limits.max_column_count}",
      row: acc.line,
      column: nil
    }
  end

  defp ragged_row_error(acc, count) do
    %{
      type: :ragged_row,
      message: "row has #{count} columns; expected #{acc.column_count}",
      row: acc.line,
      column: nil
    }
  end

  defp cell_error(row, column, size, max) do
    %{
      type: :cell_too_long,
      message: "cell is #{size} bytes; the maximum is #{max}",
      row: row,
      column: column
    }
  end

  defp strip_eol(line) do
    trimmed = String.trim_trailing(line, "\n")
    String.trim_trailing(trimmed, "\r")
  end

  # Splits a single CSV line into fields, honoring double-quoted values and
  # escaped quotes (`""`). Matching is byte-based: the comma and quote markers
  # are single-byte ASCII, so multi-byte UTF-8 characters pass through intact.
  defp split_fields(line), do: do_split(line, "", [], false)

  defp do_split(<<?", ?", rest::binary>>, current, acc, true) do
    do_split(rest, <<current::binary, ?">>, acc, true)
  end

  defp do_split(<<?", rest::binary>>, current, acc, quoted?) do
    do_split(rest, current, acc, not quoted?)
  end

  defp do_split(<<?,, rest::binary>>, current, acc, false) do
    do_split(rest, "", [current | acc], false)
  end

  defp do_split(<<char, rest::binary>>, current, acc, quoted?) do
    do_split(rest, <<current::binary, char>>, acc, quoted?)
  end

  defp do_split(<<>>, current, acc, _quoted?), do: Enum.reverse([current | acc])

  defp do_truncate(header_line, data_lines, limits, original_byte_size) do
    header = split_fields(header_line)
    keep_cols = min(length(header), limits.max_column_count)
    dropped_columns = length(header) - keep_cols

    {header_fields, header_truncated} =
      header |> Enum.take(keep_cols) |> clamp_cells(limits.max_cell_length)

    rows = Enum.map(data_lines, &split_fields/1)
    {kept_rows, dropped_by_count} = take_rows(rows, limits.max_row_count)

    processed =
      Enum.map(kept_rows, fn fields ->
        {clamped, n} = fields |> Enum.take(keep_cols) |> clamp_cells(limits.max_cell_length)
        {join_fields(clamped), n}
      end)

    header_out = join_fields(header_fields)

    {row_lines, cell_truncations, dropped_by_bytes} =
      fit_bytes(header_out, processed, limits.max_byte_size)

    content = build_content(header_out, row_lines)

    summary = %{
      dropped_rows: dropped_by_count + dropped_by_bytes,
      dropped_columns: dropped_columns,
      truncated_cells: header_truncated + cell_truncations,
      original_byte_size: original_byte_size,
      new_byte_size: byte_size(content)
    }

    {content, summary}
  end

  defp take_rows(rows, max) do
    kept = Enum.take(rows, max)
    {kept, length(rows) - length(kept)}
  end

  defp clamp_cells(fields, max) do
    Enum.map_reduce(fields, 0, fn field, truncated ->
      if byte_size(field) > max do
        {safe_byte_slice(field, max), truncated + 1}
      else
        {field, truncated}
      end
    end)
  end

  # Keeps whole rows only: accumulates data lines while the running total stays
  # within `max`, and once a line would overflow, drops it and every line after
  # it — so the result parses cleanly with no split row or multibyte character.
  defp fit_bytes(header_line, processed, max) do
    header_bytes = byte_size(header_line) + 1

    {kept, _bytes, truncations, dropped} =
      Enum.reduce(processed, {[], header_bytes, 0, 0}, fn {line, n}, {kept, bytes, tc, dropped} ->
        line_bytes = byte_size(line) + 1

        if dropped == 0 and bytes + line_bytes <= max do
          {[line | kept], bytes + line_bytes, tc + n, dropped}
        else
          {kept, bytes, tc, dropped + 1}
        end
      end)

    {Enum.reverse(kept), truncations, dropped}
  end

  defp build_content(header_line, []), do: header_line <> "\n"
  defp build_content(header_line, rows), do: header_line <> "\n" <> Enum.join(rows, "\n") <> "\n"

  defp join_fields(fields), do: Enum.map_join(fields, ",", &escape_field/1)

  defp escape_field(field) do
    if String.contains?(field, [",", "\"", "\n", "\r"]) do
      ~s(") <> String.replace(field, ~s("), ~s("")) <> ~s(")
    else
      field
    end
  end

  defp safe_byte_slice(str, max) do
    str |> binary_part(0, min(byte_size(str), max)) |> trim_partial_utf8()
  end

  defp trim_partial_utf8(bin) do
    if bin == "" or String.valid?(bin) do
      bin
    else
      trim_partial_utf8(binary_part(bin, 0, byte_size(bin) - 1))
    end
  end

  defp empty_truncation_summary(byte_size) do
    %{
      dropped_rows: 0,
      dropped_columns: 0,
      truncated_cells: 0,
      original_byte_size: byte_size,
      new_byte_size: byte_size
    }
  end

  # Mirrors `File.stream!(path, [], :line)` for an in-memory binary: each element
  # is a line including its trailing newline, with a final unterminated line
  # yielded as-is, so byte accounting matches the on-disk parse.
  defp line_stream(content) do
    Stream.unfold(content, fn
      "" ->
        nil

      rest ->
        case :binary.match(rest, "\n") do
          :nomatch ->
            {rest, ""}

          {pos, 1} ->
            {binary_part(rest, 0, pos + 1), binary_part(rest, pos + 1, byte_size(rest) - pos - 1)}
        end
    end)
  end
end
