defmodule DataSymphony.MappingStrategies do
  @moduledoc """
  Registry of pure cell-to-integer mapping strategies (MAP-1).

  A strategy turns one opaque CSV cell string into a single integer (or `nil`
  for a rest), given a derivation context and per-column params. Strategies are
  the single point where "what is a cell worth?" is decided (see
  `docs/adr/0005-integer-cells-and-row-order.md`); the same derived integer
  feeds both audio and the visualization layer, so keeping them **pure and
  deterministic** is what keeps those two in sync.

  Strategies are looked up by a **versioned string name** rather than a
  scattered `case`, so a saved sequence's mapping stays reproducible: a breaking
  change to an algorithm ships under a new name (e.g. `"linear_v2"`) instead of
  mutating the existing one. The names here are the v1 baseline.

  ## Contract

  Every strategy is a `t:strategy/0`: `(cell_string, context, params)` returning
  an integer or `nil`. An empty or `nil` cell yields `nil` (a rest). `params`
  carries per-column configuration (`:min`, `:max`, and `:buckets` for
  `bucketed`; plus the observed `:data_min`/`:data_max` column bounds consumed
  by `linear`); `context` carries sequence-wide state such as `:scale`.

  The observed column bounds are computed once per column by the note-derivation
  pipeline (MAP-3) and threaded through `params`, so strategies stay pure — they
  are handed the span rather than discovering it.

  MVP strategy set (`docs/03-domain-model.md`):

    * `"linear"` — min-max interpolation of a numeric cell from its column's
      observed `[data_min, data_max]` span onto the output range `[min, max]`.
    * `"string_sum"` — sum of the cell's character codes, folded into range.
    * `"string_sum_mod_scale"` — `string_sum`, then snapped to the active scale.
    * `"parity_gate"` — even/odd of `string_sum` → on/off, for the `gate` role.
    * `"bucketed"` — hash of the cell into one of N buckets.
  """

  @typedoc "A sequence-wide derivation context (e.g. the active musical scale)."
  @type context :: %{optional(:scale) => String.t()}

  @typedoc """
  Per-column strategy parameters.

  `:min`/`:max` are the output range; `:data_min`/`:data_max` are the column's
  observed value span (used by `linear` to interpolate); `:buckets` is the
  `bucketed` count.
  """
  @type params :: %{
          optional(:min) => integer(),
          optional(:max) => integer(),
          optional(:data_min) => number(),
          optional(:data_max) => number(),
          optional(:buckets) => pos_integer()
        }

  @typedoc "A pure cell-to-integer strategy function."
  @type strategy :: (String.t() | nil, context(), params() -> integer() | nil)

  # Default output range when a column supplies no explicit :min/:max.
  @default_min 0
  @default_max 127

  # Default bucket count for `bucketed` — one per chromatic pitch class.
  @default_buckets 12

  # Semitone offsets (from the tonic) of each supported scale's pitch classes.
  @scale_intervals %{
    "major" => [0, 2, 4, 5, 7, 9, 11],
    "minor" => [0, 2, 3, 5, 7, 8, 10],
    "pentatonic" => [0, 2, 4, 7, 9]
  }

  @registry %{
    "linear" => &__MODULE__.linear/3,
    "string_sum" => &__MODULE__.string_sum/3,
    "string_sum_mod_scale" => &__MODULE__.string_sum_mod_scale/3,
    "parity_gate" => &__MODULE__.parity_gate/3,
    "bucketed" => &__MODULE__.bucketed/3
  }

  @doc "Lists every registered strategy name, sorted for stable discovery."
  @spec names() :: [String.t()]
  def names, do: @registry |> Map.keys() |> Enum.sort()

  @doc """
  Fetches the strategy function registered under `name`.

  Returns `{:ok, strategy}` or `{:error, :unknown_strategy}`, so callers can
  compose it in a `with` chain rather than branch on a nil lookup.
  """
  @spec fetch(String.t()) :: {:ok, strategy()} | {:error, :unknown_strategy}
  def fetch(name) when is_binary(name) do
    case Map.fetch(@registry, name) do
      {:ok, strategy} -> {:ok, strategy}
      :error -> {:error, :unknown_strategy}
    end
  end

  @doc """
  Derives an integer (or `nil`) for `cell` using the strategy named `name`.

  Returns `{:ok, integer | nil}`, or `{:error, :unknown_strategy}` when no
  strategy is registered under `name`.
  """
  @spec apply(String.t(), String.t() | nil, context(), params()) ::
          {:ok, integer() | nil} | {:error, :unknown_strategy}
  def apply(name, cell, context \\ %{}, params \\ %{}) do
    with {:ok, strategy} <- fetch(name) do
      {:ok, strategy.(cell, context, params)}
    end
  end

  @doc """
  Interpolates a numeric `cell` from its column's observed span onto the range.

  When `params` carries the column's `:data_min`/`:data_max` bounds, the value
  is mapped proportionally from `[data_min, data_max]` onto the output range
  `[min, max]` (min-max normalization), then clamped as a rounding guard — so
  values spread across the range instead of piling up at the endpoints. A
  constant column (`data_min == data_max`) yields the range midpoint. Without
  bounds, it falls back to clamping the raw value into `[min, max]`.
  """
  @spec linear(String.t() | nil, context(), params()) :: integer() | nil
  def linear(cell, _context, params) do
    {min, max} = range(params)

    with value when is_integer(value) <- parse_number(cell),
         {:bounds, data_min, data_max} <- resolve_data_bounds(params, value) do
      interpolate(value, data_min, data_max, min, max)
    else
      nil -> nil
      {:clamp, value} -> clamp(value, min, max)
    end
  end

  @doc "Sum of the cell's character codes, folded into `[min, max]`."
  @spec string_sum(String.t() | nil, context(), params()) :: integer() | nil
  def string_sum(cell, _context, params) do
    with sum when is_integer(sum) <- char_sum(cell) do
      {min, max} = range(params)
      min + rem(sum, max - min + 1)
    end
  end

  @doc "`string_sum/3`, then snapped onto the active scale's pitch classes."
  @spec string_sum_mod_scale(String.t() | nil, context(), params()) :: integer() | nil
  def string_sum_mod_scale(cell, context, params) do
    with pitch when is_integer(pitch) <- string_sum(cell, context, params) do
      snap_to_scale(pitch, Map.get(context, :scale, "major"))
    end
  end

  @doc "Even/odd of the cell's character sum → `1` (on) or `0` (off)."
  @spec parity_gate(String.t() | nil, context(), params()) :: integer() | nil
  def parity_gate(cell, _context, _params) do
    with sum when is_integer(sum) <- char_sum(cell) do
      1 - rem(sum, 2)
    end
  end

  @doc "Hashes the cell into one of `:buckets` buckets (default 12)."
  @spec bucketed(String.t() | nil, context(), params()) :: integer() | nil
  def bucketed(cell, _context, params) do
    with sum when is_integer(sum) <- char_sum(cell) do
      rem(sum, Map.get(params, :buckets, @default_buckets))
    end
  end

  # Sum of a cell's Unicode codepoints, or nil for a blank/nil cell (a rest).
  defp char_sum(nil), do: nil

  defp char_sum(cell) when is_binary(cell) do
    case String.trim(cell) do
      "" -> nil
      _ -> cell |> String.to_charlist() |> Enum.sum()
    end
  end

  # Parse a cell as an integer, tolerating surrounding whitespace and floats
  # (truncated toward zero); nil for anything non-numeric or blank.
  defp parse_number(nil), do: nil

  defp parse_number(cell) when is_binary(cell) do
    trimmed = String.trim(cell)

    case Integer.parse(trimmed) do
      {int, ""} -> int
      _ -> parse_float(trimmed)
    end
  end

  defp parse_float(trimmed) do
    case Float.parse(trimmed) do
      {float, ""} -> trunc(float)
      _ -> nil
    end
  end

  # Snap a pitch to the nearest-below pitch class of the scale, preserving
  # octave. Full quantization semantics are MAP-4's remit; this keeps
  # `string_sum_mod_scale` deterministic and in-key in the meantime.
  defp snap_to_scale(pitch, scale) do
    intervals = Map.get(@scale_intervals, scale, @scale_intervals["major"])
    octave = div(pitch, 12) * 12
    pitch_class = rem(pitch, 12)

    allowed =
      intervals
      |> Enum.filter(&(&1 <= pitch_class))
      |> List.last()
      |> Kernel.||(List.first(intervals))

    octave + allowed
  end

  defp range(params) do
    {Map.get(params, :min, @default_min), Map.get(params, :max, @default_max)}
  end

  # Resolves how `linear` should map `value`: `{:bounds, data_min, data_max}` to
  # interpolate from the column's observed span, or `{:clamp, value}` when
  # either bound is absent (fall back to clamping the raw value).
  defp resolve_data_bounds(params, value) do
    case {Map.get(params, :data_min), Map.get(params, :data_max)} do
      {data_min, data_max} when is_number(data_min) and is_number(data_max) ->
        {:bounds, data_min, data_max}

      _ ->
        {:clamp, value}
    end
  end

  # Map `value` from `[data_min, data_max]` onto `[out_min, out_max]`, clamping
  # as a rounding guard. A constant column yields the range midpoint (matching
  # the browser prototype's `mapRange`).
  defp interpolate(_value, data_min, data_max, out_min, out_max)
       when data_min == data_max,
       do: clamp(div(out_min + out_max, 2), out_min, out_max)

  defp interpolate(value, data_min, data_max, out_min, out_max) do
    scaled = out_min + (value - data_min) * (out_max - out_min) / (data_max - data_min)
    clamp(round(scaled), out_min, out_max)
  end

  defp clamp(value, min, max), do: value |> max(min) |> min(max)
end
