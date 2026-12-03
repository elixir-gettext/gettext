defmodule Gettext.FuzzyTest do
  use ExUnit.Case, async: true

  alias Gettext.Fuzzy
  alias Expo.Message

  describe "jaro_distance/2" do
    test "compares the distance of the msgid" do
      assert Fuzzy.jaro_distance({nil, "foo"}, {nil, "foo"}) == 1.0
      assert Fuzzy.jaro_distance({nil, "foo"}, {nil, "foos"}) > 0.0
      assert Fuzzy.jaro_distance({nil, "foo"}, {nil, "bar"}) == 0.0
    end

    test "with one message and one plural message, only the msgids are compared" do
      assert Fuzzy.jaro_distance({nil, "foo"}, {nil, {"foo", "bar"}}) == 1.0
      assert Fuzzy.jaro_distance({nil, {"foo", "bar"}}, {nil, "foo"}) == 1.0
    end

    test "completely ignores the msgctxt in the key when calculating the distance" do
      assert Fuzzy.jaro_distance({"a", "foo"}, {"b", "foo"}) == 1.0
      assert Fuzzy.jaro_distance({"same", "foo"}, {"same", "bar"}) == 0.0
    end
  end

  describe "find_match/3" do
    test "returns the candidate with the highest distance" do
      assert find_match(["hello", "hello world", "hello world!!"], "hello world!", 0.8) ==
               "hello world!!"
    end

    test "returns nil if no candidate reaches the threshold" do
      assert find_match(["hello world"], "goodbye", 0.8) == nil
      # Same graphemes, but too far apart to match.
      assert find_match(["abcd"], "dcba", 0.8) == nil
      assert find_match([], "hello world", 0.0) == nil
    end

    test "matches candidates whose distance is the threshold" do
      # Four matching graphemes out of four and eight, with no transpositions:
      # the Jaro distance is (4/4 + 4/8 + 1) / 3 = 5/6.
      for suffix <- ["WXYZ", String.duplicate("e\u0301", 4), String.duplicate("👩‍👩‍👧‍👦", 4)] do
        assert find_match(["abcd"], "abcd" <> suffix, 5 / 6) == "abcd"
        assert find_match(["abcd"], "abcd" <> suffix, 5 / 6 + 1.0e-15) == nil
        assert find_match(["abcd" <> suffix], "abcd", 5 / 6) == "abcd" <> suffix
        assert find_match(["abcd" <> suffix], "abcd", 5 / 6 + 1.0e-15) == nil
      end

      # Three matching graphemes that are the same one: (3/4 + 3/6 + 1) / 3 = 3/4.
      for {candidate, msgid} <- [{"aaab", "aaaccc"}, {"aaaaaa", "aaab"}] do
        assert find_match([candidate], msgid, 0.75) == candidate
        assert find_match([candidate], msgid, 0.75 + 1.0e-15) == nil
      end
    end

    test "returns the first of the candidates with the highest distance" do
      first = %Message.Singular{msgctxt: ["first"], msgid: ["abcd"]}
      second = %Message.Singular{msgctxt: ["second"], msgid: ["abcd"]}
      worse = %Message.Singular{msgid: ["abce"]}

      for {messages, expected} <- [
            {[worse, first, second], first},
            {[second, first, worse], second}
          ] do
        candidates = Fuzzy.candidates(Enum.map(messages, &{Message.key(&1), &1}))
        assert Fuzzy.find_match(candidates, {nil, "abcd!"}, 0.7) == expected
      end
    end

    test "completely ignores the msgctxt in the key" do
      message = %Message.Singular{msgctxt: ["context"], msgid: ["foo"]}
      candidates = Fuzzy.candidates([{Message.key(message), message}])

      assert Fuzzy.find_match(candidates, {"other context", "foo"}, 1.0) == message
    end

    test "matches any candidate if the threshold is zero" do
      assert find_match(["abcd"], "wxyz", 0.0) == "abcd"
      assert find_match(["abcd"], "", 0.0) == "abcd"
      assert find_match([""], "abcd", 0.0) == ""
    end
  end

  describe "merge/2" do
    test "two messages" do
      message_1 = %Message.Singular{msgid: ["foo"]}
      message_2 = %Message.Singular{msgid: ["foos"], msgstr: ["bar"]}

      assert %Message.Singular{} = message = Fuzzy.merge(message_1, message_2)

      assert message.msgid == ["foo"]
      assert message.msgstr == ["bar"]
      assert Message.has_flag?(message, "fuzzy")
    end

    test "a message and a plural message" do
      message_1 = %Message.Singular{msgid: ["foo"]}

      message_2 = %Message.Plural{
        msgid: ["foos"],
        msgid_plural: ["bar"],
        msgstr: %{0 => ["a"], 1 => ["b"]}
      }

      assert %Message.Singular{} = message = Fuzzy.merge(message_1, message_2)

      assert message.msgid == ["foo"]
      assert message.msgstr == ["a"]
      assert Message.has_flag?(message, "fuzzy")
    end

    test "a plural message and a message" do
      message_1 = %Message.Plural{
        msgid: ["foos"],
        msgid_plural: ["bar"],
        msgstr: %{0 => [], 1 => []}
      }

      message_2 = %Message.Singular{msgid: ["foo"], msgstr: ["bar"]}

      assert %Message.Plural{} = message = Fuzzy.merge(message_1, message_2)

      assert message.msgid == ["foos"]
      assert message.msgid_plural == ["bar"]
      assert message.msgstr == %{0 => ["bar"], 1 => ["bar"]}
      assert Message.has_flag?(message, "fuzzy")
    end

    test "two plural messages" do
      message_1 = %Message.Plural{msgid: ["foos"], msgid_plural: ["bar"]}

      message_2 = %Message.Plural{
        msgid: ["foo"],
        msgid_plural: ["baz"],
        msgstr: %{0 => ["a"], 1 => ["b"]}
      }

      assert %Message.Plural{} = message = Fuzzy.merge(message_1, message_2)

      assert message.msgid == ["foos"]
      assert message.msgid_plural == ["bar"]
      assert message.msgstr == %{0 => ["a"], 1 => ["b"]}
      assert Message.has_flag?(message, "fuzzy")
    end
  end

  # Returns the msgid of the candidate that matches `msgid`, if any.
  defp find_match(msgids, msgid, threshold) do
    candidates =
      Fuzzy.candidates(for msgid <- msgids, do: {{nil, msgid}, %Message.Singular{msgid: [msgid]}})

    if match = Fuzzy.find_match(candidates, {nil, msgid}, threshold) do
      IO.iodata_to_binary(match.msgid)
    end
  end
end
