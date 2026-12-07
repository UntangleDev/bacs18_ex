defmodule Bacs18.Charset do
  @moduledoc """
  Binary-level validation, formatting, and sanitisation for the Bacs Standard 18
  character set and fixed-width ASCII fields.

  Per the Pay.UK Bacs Standard 18 specification, permitted narrative characters are:

    * Uppercase ASCII letters: `A`–`Z`
    * ASCII digits: `0`–`9`
    * Space (`0x20`)
    * Punctuation: `&`, `-`, `/`, `.`

  All numeric validators inspect raw ASCII byte ranges (`?0..?9`) so signs
  (`+`/`-`), whitespace, and non-ASCII characters are strictly rejected.
  """

  @doc """
  Returns `true` if `binary` contains only valid Bacs Standard 18 ASCII characters.

  ## Examples

      iex> Bacs18.Charset.valid?("ACME VCT PLC 2026 & CO-OP.")
      true

      iex> Bacs18.Charset.valid?("DIV/2026-Q4")
      true

      iex> Bacs18.Charset.valid?("lowercase")
      false

      iex> Bacs18.Charset.valid?("O'CONNOR")
      false
  """
  @spec valid?(binary()) :: boolean()
  def valid?(binary) when is_binary(binary), do: do_valid?(binary)
  def valid?(_), do: false

  defp do_valid?(<<>>), do: true

  defp do_valid?(<<c, rest::binary>>)
       when c in ?A..?Z or c in ?0..?9 or c in [?\s, ?&, ?-, ?/, ?.] do
    do_valid?(rest)
  end

  defp do_valid?(_), do: false

  @doc """
  Returns `true` if `binary` is non-empty and contains only ASCII digits `0`–`9`.

  ## Examples

      iex> Bacs18.Charset.digits?("089999")
      true

      iex> Bacs18.Charset.digits?("-12345")
      false

      iex> Bacs18.Charset.digits?("")
      false
  """
  @spec digits?(binary()) :: boolean()
  def digits?(<<c, rest::binary>>) when c in ?0..?9, do: do_digits?(rest)
  def digits?(_), do: false

  defp do_digits?(<<>>), do: true
  defp do_digits?(<<c, rest::binary>>) when c in ?0..?9, do: do_digits?(rest)
  defp do_digits?(_), do: false

  @doc """
  Returns `true` if `binary` contains only ASCII uppercase letters `A`–`Z` and digits `0`–`9`.
  """
  @spec alphanumeric?(binary()) :: boolean()
  def alphanumeric?(<<>>), do: true

  def alphanumeric?(<<c, rest::binary>>) when c in ?A..?Z or c in ?0..?9 do
    alphanumeric?(rest)
  end

  def alphanumeric?(_), do: false

  @doc """
  Returns `true` if `binary` consists solely of ASCII spaces (`0x20`).
  """
  @spec all_spaces?(binary()) :: boolean()
  def all_spaces?(<<>>), do: true
  def all_spaces?(<<?\s, rest::binary>>), do: all_spaces?(rest)
  def all_spaces?(_), do: false

  @doc """
  Returns `true` if `binary` consists solely of ASCII zeros (`?0`).
  """
  @spec all_zeros?(binary()) :: boolean()
  def all_zeros?(<<>>), do: true
  def all_zeros?(<<?0, rest::binary>>), do: all_zeros?(rest)
  def all_zeros?(_), do: false

  @doc """
  Parses a non-empty binary of pure ASCII digits `0`–`9` into an unsigned integer.

  Unlike `String.to_integer/1`, rejects leading `+` or `-` signs and whitespace.

  ## Examples

      iex> Bacs18.Charset.parse_uint("0000010050")
      {:ok, 10050}

      iex> Bacs18.Charset.parse_uint("000000")
      {:ok, 0}

      iex> Bacs18.Charset.parse_uint("+00100")
      :error
  """
  @spec parse_uint(binary()) :: {:ok, non_neg_integer()} | :error
  def parse_uint(<<c, rest::binary>>) when c in ?0..?9 do
    do_parse_uint(rest, c - ?0)
  end

  def parse_uint(_), do: :error

  defp do_parse_uint(<<>>, acc), do: {:ok, acc}

  defp do_parse_uint(<<c, rest::binary>>, acc) when c in ?0..?9 do
    do_parse_uint(rest, acc * 10 + (c - ?0))
  end

  defp do_parse_uint(_, _acc), do: :error

  @doc """
  Formats a non-negative integer as a zero-padded ASCII binary of exact `width` bytes.

  Returns `{:error, :overflow}` rather than silently truncating if the integer
  requires more than `width` decimal digits.

  ## Examples

      iex> Bacs18.Charset.format_uint(125_050, 11)
      {:ok, "00000125050"}

      iex> Bacs18.Charset.format_uint(1000, 3)
      {:error, :overflow}
  """
  @spec format_uint(integer(), pos_integer()) ::
          {:ok, binary()} | {:error, :negative | :overflow | :invalid_type}
  def format_uint(value, width) when is_integer(value) and is_integer(width) and width > 0 do
    if value < 0 do
      {:error, :negative}
    else
      digits = Integer.to_string(value)
      len = byte_size(digits)

      cond do
        len == width -> {:ok, digits}
        len < width -> {:ok, :binary.copy(<<?0>>, width - len) <> digits}
        true -> {:error, :overflow}
      end
    end
  end

  def format_uint(_, _), do: {:error, :invalid_type}

  @doc """
  Validates a Bacs text string and right-pads it with ASCII spaces (`0x20`) to
  exact `width` bytes.

  Returns `{:error, :too_long}` if `byte_size(text) > width` or
  `{:error, :invalid_charset}` if any byte falls outside the Bacs Standard 18 charset.

  ## Examples

      iex> Bacs18.Charset.format_text("CONTRA", 18)
      {:ok, "CONTRA            "}

      iex> Bacs18.Charset.format_text("bad!", 18)
      {:error, :invalid_charset}
  """
  @spec format_text(binary(), pos_integer()) ::
          {:ok, binary()} | {:error, :too_long | :invalid_charset | :invalid_type}
  def format_text(text, width) when is_binary(text) and is_integer(width) and width > 0 do
    len = byte_size(text)

    cond do
      len > width -> {:error, :too_long}
      not valid?(text) -> {:error, :invalid_charset}
      len == width -> {:ok, text}
      true -> {:ok, text <> :binary.copy(<<?\s>>, width - len)}
    end
  end

  def format_text(_, _), do: {:error, :invalid_type}

  @doc """
  Validates an exact-width ASCII digits binary.
  """
  @spec format_digits(binary(), pos_integer()) ::
          {:ok, binary()} | {:error, :invalid_length | :invalid_digits | :invalid_type}
  def format_digits(value, width) when is_binary(value) and is_integer(width) and width > 0 do
    cond do
      byte_size(value) != width -> {:error, :invalid_length}
      not digits?(value) -> {:error, :invalid_digits}
      true -> {:ok, value}
    end
  end

  def format_digits(_, _), do: {:error, :invalid_type}

  @doc """
  Trims trailing ASCII space (`0x20`) bytes from a fixed-width field.

  Preserves leading spaces and does not touch non-space bytes.
  """
  @spec trim_trailing_spaces(binary()) :: binary()
  def trim_trailing_spaces(binary) when is_binary(binary) do
    new_size = find_last_non_space(binary, byte_size(binary))
    binary_part(binary, 0, new_size)
  end

  defp find_last_non_space(_binary, 0), do: 0

  defp find_last_non_space(binary, idx) do
    if :binary.at(binary, idx - 1) == ?\s do
      find_last_non_space(binary, idx - 1)
    else
      idx
    end
  end

  @doc """
  Converts an arbitrary UTF-8 string into a Bacs Standard 18-compliant uppercase
  ASCII string.

  Normalisation rules:
    * Decomposes accented Latin characters (e.g. `é` → `E`, `ü` → `U`) via Unicode NFD
    * Uppercases ASCII `a`–`z`
    * Drops apostrophes (`'`, `’`) so names like `"O'Connor"` become `"OCONNOR"`
    * Replaces unsupported characters with ASCII space
    * Collapses consecutive spaces and trims leading/trailing spaces
    * Optionally truncates to `:max_length` bytes

  ## Examples

      iex> Bacs18.Charset.sanitise("Renée O'Connor-Smith")
      "RENEE OCONNOR-SMITH"

      iex> Bacs18.Charset.sanitise("Northern Venture Trust (Ord)", max_length: 18)
      "NORTHERN VENTURE T"
  """
  @spec sanitise(String.t(), keyword()) :: String.t()
  def sanitise(text, opts \\ []) when is_binary(text) and is_list(opts) do
    max_length = Keyword.get(opts, :max_length)

    nfd =
      case :unicode.characters_to_nfd_binary(text) do
        bin when is_binary(bin) -> bin
        _ -> text
      end

    cleaned =
      nfd
      |> transliterate_bytes([])
      |> Enum.reverse()
      |> IO.iodata_to_binary()
      |> collapse_spaces()

    case max_length do
      n when is_integer(n) and n >= 0 and byte_size(cleaned) > n ->
        cleaned |> binary_part(0, n) |> trim_trailing_spaces()

      _ ->
        cleaned
    end
  end

  defp transliterate_bytes(<<>>, acc), do: acc

  # Straight and curly apostrophes are dropped so surnames stay intact (O'Connor -> OCONNOR).
  defp transliterate_bytes(<<?', rest::binary>>, acc), do: transliterate_bytes(rest, acc)

  defp transliterate_bytes(<<0xE2, 0x80, 0x99, rest::binary>>, acc),
    do: transliterate_bytes(rest, acc)

  defp transliterate_bytes(<<0xE2, 0x80, 0x98, rest::binary>>, acc),
    do: transliterate_bytes(rest, acc)

  # En-dash / em-dash -> ASCII hyphen
  defp transliterate_bytes(<<0xE2, 0x80, 0x93, rest::binary>>, acc),
    do: transliterate_bytes(rest, [?- | acc])

  defp transliterate_bytes(<<0xE2, 0x80, 0x94, rest::binary>>, acc),
    do: transliterate_bytes(rest, [?- | acc])

  # Common non-decomposing Latin characters
  defp transliterate_bytes(<<"ß", rest::binary>>, acc),
    do: transliterate_bytes(rest, [?S, ?S | acc])

  defp transliterate_bytes(<<"æ", rest::binary>>, acc),
    do: transliterate_bytes(rest, [?E, ?A | acc])

  defp transliterate_bytes(<<"Æ", rest::binary>>, acc),
    do: transliterate_bytes(rest, [?E, ?A | acc])

  defp transliterate_bytes(<<"ø", rest::binary>>, acc), do: transliterate_bytes(rest, [?O | acc])
  defp transliterate_bytes(<<"Ø", rest::binary>>, acc), do: transliterate_bytes(rest, [?O | acc])
  defp transliterate_bytes(<<"ł", rest::binary>>, acc), do: transliterate_bytes(rest, [?L | acc])
  defp transliterate_bytes(<<"Ł", rest::binary>>, acc), do: transliterate_bytes(rest, [?L | acc])

  # Valid Bacs ASCII characters
  defp transliterate_bytes(<<c, rest::binary>>, acc)
       when c in ?A..?Z or c in ?0..?9 or c in [?\s, ?&, ?-, ?/, ?.] do
    transliterate_bytes(rest, [c | acc])
  end

  # Lowercase ASCII -> Uppercase ASCII
  defp transliterate_bytes(<<c, rest::binary>>, acc) when c in ?a..?z do
    transliterate_bytes(rest, [c - 32 | acc])
  end

  # Combining diacritical marks (U+0300..U+036F) after NFD decomposition -> drop
  defp transliterate_bytes(<<cp::utf8, rest::binary>>, acc) when cp in 0x0300..0x036F do
    transliterate_bytes(rest, acc)
  end

  # Any other valid UTF-8 codepoint -> space
  defp transliterate_bytes(<<_cp::utf8, rest::binary>>, acc) do
    transliterate_bytes(rest, [?\s | acc])
  end

  # Invalid raw byte -> space
  defp transliterate_bytes(<<_byte, rest::binary>>, acc) do
    transliterate_bytes(rest, [?\s | acc])
  end

  defp collapse_spaces(binary) do
    binary
    |> do_collapse_spaces(true, [])
    |> Enum.reverse()
    |> IO.iodata_to_binary()
    |> trim_trailing_spaces()
  end

  defp do_collapse_spaces(<<>>, _prev_space?, acc), do: acc

  defp do_collapse_spaces(<<?\s, rest::binary>>, true, acc),
    do: do_collapse_spaces(rest, true, acc)

  defp do_collapse_spaces(<<?\s, rest::binary>>, false, acc),
    do: do_collapse_spaces(rest, true, [?\s | acc])

  defp do_collapse_spaces(<<c, rest::binary>>, _prev_space?, acc),
    do: do_collapse_spaces(rest, false, [c | acc])
end
