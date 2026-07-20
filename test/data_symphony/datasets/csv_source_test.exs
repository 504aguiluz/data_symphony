defmodule DataSymphony.Datasets.CSVSourceTest do
  @moduledoc """
  Guards DS-2 (#15): `CSVSource` polymorphic embed variant.

  1. `CSVSource` embed module with metadata fields.
  2. `default_mapping/1` returns a usable default from dataset metadata.
  3. Embed validated and covered by tests.
  """

  use DataSymphony.DataCase, async: true

  alias DataSymphony.Datasets.CSVSource

  describe "changeset/2" do
    test "is valid with the source metadata fields present" do
      params = %{
        "original_filename" => "sales.csv",
        "uploaded_at" => ~U[2026-06-30 12:00:00Z]
      }

      changeset = CSVSource.changeset(%CSVSource{}, params)

      assert changeset.valid?
      assert get_field(changeset, :original_filename) == "sales.csv"
      assert get_field(changeset, :uploaded_at) == ~U[2026-06-30 12:00:00Z]
    end

    test "rejects source data missing required metadata fields" do
      changeset = CSVSource.changeset(%CSVSource{}, %{})

      refute changeset.valid?
      errors = errors_on(changeset)
      assert "can't be blank" in errors.original_filename
      assert "can't be blank" in errors.uploaded_at
    end
  end

  describe "default_mapping/1" do
    test "includes the global tempo, scale, and quantize defaults" do
      mapping = CSVSource.default_mapping(["revenue", "orders", "date"])

      assert mapping.tempo_bpm == 120
      assert mapping.scale == "major"
      assert mapping.quantize == "1/16"
    end

    test "assigns pitch, velocity, and duration to the leading headers in order" do
      mapping = CSVSource.default_mapping(["revenue", "orders", "date"])

      assert mapping.columns["revenue"] == %{
               role: "pitch",
               strategy: "linear",
               min: 0,
               max: 127
             }

      assert mapping.columns["orders"] == %{
               role: "velocity",
               strategy: "linear",
               min: 0,
               max: 127
             }

      assert mapping.columns["date"] == %{
               role: "duration",
               strategy: "string_sum",
               min: 100,
               max: 800
             }
    end

    test "marks headers beyond the assigned roles as unassigned" do
      mapping = CSVSource.default_mapping(["a", "b", "c", "d", "e"])

      assert mapping.columns["d"] == %{role: "unassigned"}
      assert mapping.columns["e"] == %{role: "unassigned"}
    end

    test "produces an entry for every header" do
      headers = ["a", "b", "c", "d"]
      mapping = CSVSource.default_mapping(headers)

      assert mapping.columns |> Map.keys() |> Enum.sort() == Enum.sort(headers)
    end

    test "handles fewer headers than default roles" do
      mapping = CSVSource.default_mapping(["only"])

      assert mapping.columns == %{
               "only" => %{role: "pitch", strategy: "linear", min: 0, max: 127}
             }
    end

    test "is usable with no headers, yielding globals and an empty column map" do
      mapping = CSVSource.default_mapping([])

      assert mapping.tempo_bpm == 120
      assert mapping.scale == "major"
      assert mapping.quantize == "1/16"
      assert mapping.columns == %{}
    end
  end
end
