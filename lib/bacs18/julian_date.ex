defmodule Bacs18.JulianDate do
  @moduledoc """
  Parser and encoder for the 6-byte Bacs Standard 18 Julian date format (`bYYDDD`).

  Per ISO 1001 and the Pay.UK Bacs Standard 18 specification, label and multi-day
  record dates occupy exactly 6 bytes:

    * Byte 1: leading ASCII space (`0x20`, denoted `b`)
    * Bytes 2–3: 2-digit year `YY` (`00`–`99`)
    * Bytes 4–6: 3-digit ordinal day of year `DDD` (`001`–`365`, or `366` in leap years)

  Optional date fields (such as `HDR1` expiration date) may also contain 6 ASCII
  spaces (`"      "`) or the zero sentinel (`" 00000"`).
  """

  alias Bacs18.Error

  @default_pivot 70

  @type option ::
          {:pivot, 0..100}
          | {:century, 1900 | 2000}

  @doc """
  Parses a mandatory 6-byte `bYYDDD` Julian date binary into a `%Date{}`.

  ## Options

    * `:pivot` (`0..100`, default: `#{@default_pivot}`) - 2-digit years strictly
      below `:pivot` map to `2000 + yy`; years `>= :pivot` map to `1900 + yy`.
    * `:century` (`1900 | 2000`) - overrides `:pivot` with a fixed base century.

  ## Examples

      iex> Bacs18.JulianDate.parse(" 26001")
      {:ok, ~D[2026-01-01]}

      iex> Bacs18.JulianDate.parse(" 24366")
      {:ok, ~D[2024-12-31]}

      iex> {:error, %Bacs18.Error{reason: :invalid_date}} = Bacs18.JulianDate.parse(" 26366")
      iex> :matched
      :matched
  """
  @spec parse(binary(), [option()]) :: {:ok, Date.t()} | {:error, Error.t()}
  def parse(raw, opts \\ [])

  def parse(<<" ", y1, y2, d1, d2, d3>> = raw, opts)
      when y1 in ?0..?9 and y2 in ?0..?9 and d1 in ?0..?9 and d2 in ?0..?9 and d3 in ?0..?9 and
             is_list(opts) do
    yy = (y1 - ?0) * 10 + (y2 - ?0)
    ddd = (d1 - ?0) * 100 + (d2 - ?0) * 10 + (d3 - ?0)
    year = resolve_year(yy, opts)
    max_day = if Calendar.ISO.leap_year?(year), do: 366, else: 365

    if ddd >= 1 and ddd <= max_day do
      {:ok, Date.add(Date.new!(year, 1, 1), ddd - 1)}
    else
      {:error,
       Error.new(
         :invalid_date,
         "day of year #{ddd} out of range 1..#{max_day} for year #{year}",
         value: raw
       )}
    end
  end

  def parse(raw, _opts) do
    {:error,
     Error.new(
       :invalid_date,
       "expected 6-byte Bacs Julian date in format ' YYDDD'",
       value: raw
     )}
  end

  @doc """
  Parses an optional 6-byte `bYYDDD` Julian date field.

  Returns `{:ok, nil}` for `"      "` (6 spaces) or `" 00000"`.

  ## Examples

      iex> Bacs18.JulianDate.parse_optional("      ")
      {:ok, nil}

      iex> Bacs18.JulianDate.parse_optional(" 00000")
      {:ok, nil}

      iex> Bacs18.JulianDate.parse_optional(" 26341")
      {:ok, ~D[2026-12-07]}
  """
  @spec parse_optional(binary(), [option()]) :: {:ok, Date.t() | nil} | {:error, Error.t()}
  def parse_optional(raw, opts \\ [])
  def parse_optional("      ", _opts), do: {:ok, nil}
  def parse_optional(" 00000", _opts), do: {:ok, nil}
  def parse_optional(raw, opts), do: parse(raw, opts)

  @doc """
  Encodes a `%Date{}` (years `1900..2099`) into a 6-byte `bYYDDD` Julian date binary.

  ## Examples

      iex> Bacs18.JulianDate.encode(~D[2026-12-07])
      {:ok, " 26341"}

      iex> Bacs18.JulianDate.encode(~D[2024-12-31])
      {:ok, " 24366"}
  """
  @spec encode(Date.t()) :: {:ok, <<_::48>>} | {:error, Error.t()}
  def encode(%Date{year: year} = date) when year in 1900..2099 do
    yy = rem(year, 100)
    ddd = Date.day_of_year(date)

    y1 = div(yy, 10) + ?0
    y2 = rem(yy, 10) + ?0
    d1 = div(ddd, 100) + ?0
    d2 = rem(div(ddd, 10), 10) + ?0
    d3 = rem(ddd, 10) + ?0

    {:ok, <<?\s, y1, y2, d1, d2, d3>>}
  end

  def encode(%Date{year: year} = date) do
    {:error,
     Error.new(
       :invalid_date,
       "date year #{year} outside supported 2-digit Bacs Julian range 1900..2099",
       value: date
     )}
  end

  def encode(other) do
    {:error, Error.new(:invalid_date, "expected a %Date{} struct", value: other)}
  end

  @doc """
  Encodes an optional `%Date{}` (or `nil`) into a 6-byte Julian date field.

  ## Options

    * `:blank` (`:spaces | :zeros`, default: `:spaces`) - wire encoding used for `nil`
      (`"      "` or `" 00000"`).
  """
  @spec encode_optional(Date.t() | nil, keyword()) :: {:ok, <<_::48>>} | {:error, Error.t()}
  def encode_optional(date, opts \\ [])

  def encode_optional(nil, opts) do
    case Keyword.get(opts, :blank, :spaces) do
      :spaces -> {:ok, "      "}
      :zeros -> {:ok, " 00000"}
      other -> {:error, Error.new(:invalid_field, "invalid :blank date option", value: other)}
    end
  end

  def encode_optional(date, _opts), do: encode(date)

  defp resolve_year(yy, opts) do
    case Keyword.fetch(opts, :century) do
      {:ok, century} when century in [1900, 2000] ->
        century + yy

      :error ->
        pivot = Keyword.get(opts, :pivot, @default_pivot)
        if yy < pivot, do: 2000 + yy, else: 1900 + yy
    end
  end
end
