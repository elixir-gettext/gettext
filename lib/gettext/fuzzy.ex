defmodule Gettext.Fuzzy do
  @moduledoc false

  alias Expo.Message

  @type message_key :: {binary | nil, binary | {binary, binary}}

  @typep key :: {msgctxt :: binary | nil, msgid :: binary}

  @type candidates :: [{Message.t(), key, non_neg_integer, map}]

  @doc """
  Prepares the given messages to be searched by `find_match/3`.

  `messages` are `{key, message}` tuples. Computing the Jaro distance between
  two msgids is expensive, so this function counts the graphemes of each msgid
  once. This lets `find_match/3` tell that most of the messages are too
  different from the one it looks for without computing their distance.
  """
  @spec candidates(Enumerable.t({key, Message.t()})) :: candidates
  def candidates(messages) do
    Enum.map(messages, fn {{_msgctxt, msgid} = key, message} ->
      {size, counts} = count_graphemes(msgid)
      {message, key, size, counts}
    end)
  end

  # A msgid that is not valid UTF-8 counts as an empty one. An empty msgid is
  # never ruled out, so String.jaro_distance/2 still decides what to do with it.
  defp count_graphemes(msgid) do
    if String.valid?(msgid) do
      graphemes = String.graphemes(msgid)
      {length(graphemes), Enum.frequencies(graphemes)}
    else
      {0, %{}}
    end
  end

  @doc """
  Finds the message that is the most similar to the message with the given key.

  `candidates` are the messages to search, as returned by `candidates/1`. The
  distance between two messages is calculated by `jaro_distance/2` and
  `threshold` is the minimum distance that means a match. If no candidate
  matches, `nil` is returned. If many candidates have the highest distance,
  the first of them is returned.
  """
  @spec find_match(candidates, key, float) :: Message.t() | nil
  def find_match(candidates, key, threshold)

  def find_match([], _key, _threshold) do
    nil
  end

  def find_match(candidates, {_msgctxt, msgid} = key, threshold) do
    {size, counts} = count_graphemes(msgid)
    # A candidate that lacks a frequent grapheme loses the most, so checking
    # those first rules out a candidate after fewer lookups.
    counts = Enum.sort_by(counts, fn {_, count} -> count end, :desc)

    {match, _distance} =
      Enum.reduce(candidates, {nil, threshold}, fn
        {message, candidate_key, candidate_size, candidate_counts}, {match, best} = acc ->
          if max_jaro_distance(min(size, candidate_size), size, candidate_size) >= best and
               enough_common?(counts, candidate_counts, size, candidate_size, size, best) do
            distance = jaro_distance(candidate_key, key)

            if distance > best or (is_nil(match) and distance == best) do
              {message, distance}
            else
              acc
            end
          else
            acc
          end
      end)

    match
  end

  # Tells if two msgids have enough graphemes in common to be at `distance` or
  # more, given the grapheme counts of both. `common` starts as the size of the
  # first msgid and is lowered by each of its graphemes that the other lacks.
  defp enough_common?([], _other, _size, _other_size, _common, _distance), do: true

  defp enough_common?([{grapheme, count} | counts], other, size, other_size, common, distance) do
    common = common - max(count - Map.get(other, grapheme, 0), 0)

    max_jaro_distance(min(common, other_size), size, other_size) >= distance and
      enough_common?(counts, other, size, other_size, common, distance)
  end

  # The Jaro distance is (m / size1 + m / size2 + (m - t) / m) / 3, where m is
  # the number of matching graphemes and t is the number of transpositions.
  # Two strings cannot have more matching graphemes than `common`, the number
  # of graphemes they share, so with no transpositions this is the highest
  # distance they can have. It mirrors the operations of the real computation,
  # so that rounding never makes it lower than the distance itself.
  defp max_jaro_distance(common, size1, size2) when size1 > 0 and size2 > 0,
    do: (common / size1 + common / size2 + 1.0) / 3

  # String.jaro_distance/2 is cheap for empty strings, so we let it decide.
  defp max_jaro_distance(_common, _size1, _size2), do: 1.0

  @doc """
  Finds the Jaro distance between the msgids of two messages.

  To mimic the behaviour of the `msgmerge` tool, this function only calculates
  the Jaro distance of the msgids of the two messages, even if one (or both)
  of them is a plural message.

  As per `msgmerge`, the msgctxt of a message is completely ignored when
  calculating the distance.
  """
  @spec jaro_distance(message_key, message_key) :: float
  def jaro_distance({_context1, key1}, {_context2, key2}) do
    jaro_distance_on_key(key1, key2)
  end

  # Apparently, msgmerge only looks at the msgid when performing fuzzy
  # matching. This means that if we have two plural messages with similar
  # msgids but very different msgid_plurals, they'll still fuzzy match.
  def jaro_distance_on_key(key1, key2) when is_binary(key1) and is_binary(key2),
    do: String.jaro_distance(key1, key2)

  def jaro_distance_on_key({key1, _}, key2) when is_binary(key2),
    do: String.jaro_distance(key1, key2)

  def jaro_distance_on_key(key1, {key2, _}) when is_binary(key1),
    do: String.jaro_distance(key1, key2)

  def jaro_distance_on_key({key1, _}, {key2, _}), do: String.jaro_distance(key1, key2)

  @doc """
  Merges a message with the corresponding fuzzy match.

  `new` is the newest message and `existing` is the existing message
  that we use to populate the msgstr of the newest message.

  Note that if `new` is a regular message, then the result will be a regular
  message; if `new` is a plural message, then the result will be a
  plural message.
  """
  @spec merge(new :: Message.t(), existing :: Message.t()) :: Message.t()
  def merge(new, existing) do
    # Everything comes from "new", except for the msgstr and the comments.
    new
    |> Map.put(:comments, existing.comments)
    |> merge_msgstr(existing)
    |> Message.append_flag("fuzzy")
  end

  defp merge_msgstr(%Message.Singular{} = new, %Message.Singular{} = existing),
    do: %{new | msgstr: existing.msgstr}

  defp merge_msgstr(%Message.Singular{} = new, %Message.Plural{} = existing),
    do: %{new | msgstr: existing.msgstr[0]}

  defp merge_msgstr(%Message.Plural{} = new, %Message.Singular{} = existing),
    do: %{new | msgstr: Map.new(new.msgstr, fn {i, _} -> {i, existing.msgstr} end)}

  defp merge_msgstr(%Message.Plural{} = new, %Message.Plural{} = existing),
    do: %{new | msgstr: existing.msgstr}
end
