defmodule Bacs18.JulianDateTest do
  use ExUnit.Case, async: true

  alias Bacs18.{Error, JulianDate}

  test "parses valid bYYDDD dates including leap years" do
    assert {:ok, ~D[2026-01-01]} == JulianDate.parse(" 26001")
    assert {:ok, ~D[2026-12-07]} == JulianDate.parse(" 26341")
    assert {:ok, ~D[2026-12-31]} == JulianDate.parse(" 26365")
    assert {:ok, ~D[2024-02-29]} == JulianDate.parse(" 24060")
    assert {:ok, ~D[2024-12-31]} == JulianDate.parse(" 24366")
    assert {:ok, ~D[2000-12-31]} == JulianDate.parse(" 00366")
  end

  test "respects pivot and fixed century options" do
    assert {:ok, ~D[1999-12-31]} == JulianDate.parse(" 99365")
    assert {:ok, ~D[2069-01-01]} == JulianDate.parse(" 69001")
    assert {:ok, ~D[1970-01-01]} == JulianDate.parse(" 70001")
    assert {:ok, ~D[2099-12-31]} == JulianDate.parse(" 99365", century: 2000)
    assert {:ok, ~D[1926-01-01]} == JulianDate.parse(" 26001", century: 1900)
    assert {:ok, ~D[2085-01-01]} == JulianDate.parse(" 85001", pivot: 90)
  end

  test "rejects invalid days, missing leading space, wrong lengths, and signs" do
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.parse(" 26000")
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.parse(" 26366")
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.parse(" 26999")
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.parse("026001")
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.parse("26001")
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.parse(" -6001")
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.parse("      ")
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.parse(nil)
  end

  test "parses and encodes optional blank dates" do
    assert {:ok, nil} == JulianDate.parse_optional("      ")
    assert {:ok, nil} == JulianDate.parse_optional(" 00000")
    assert {:ok, ~D[2026-06-15]} == JulianDate.parse_optional(" 26166")
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.parse_optional(" 26366")

    assert {:ok, "      "} == JulianDate.encode_optional(nil)
    assert {:ok, " 00000"} == JulianDate.encode_optional(nil, blank: :zeros)
    assert {:ok, " 26166"} == JulianDate.encode_optional(~D[2026-06-15])
    assert {:error, %Error{reason: :invalid_field}} = JulianDate.encode_optional(nil, blank: :bad)
  end

  test "encodes dates in 1900..2099 and rejects out-of-range years" do
    assert {:ok, " 00001"} == JulianDate.encode(~D[2000-01-01])
    assert {:ok, " 99365"} == JulianDate.encode(~D[1999-12-31])
    assert {:ok, " 99365"} == JulianDate.encode(~D[2099-12-31])
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.encode(~D[1899-12-31])
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.encode(~D[2100-01-01])
    assert {:error, %Error{reason: :invalid_date}} = JulianDate.encode("2026-01-01")
  end
end
