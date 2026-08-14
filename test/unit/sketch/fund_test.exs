defmodule Sketch.FundTest do
  use ExUnit.Case, async: true

  alias Sketch.Fund

  describe "new/0 and new/1" do
    test "empty fund" do
      fund = Fund.new()
      assert fund.balance == 0
      assert fund.total_contributed == 0
      assert fund.total_drawn == 0
    end

    test "fund with initial balance" do
      fund = Fund.new(100_000)
      assert fund.balance == 100_000
    end
  end

  describe "contribute/2" do
    test "adds to balance" do
      fund = Fund.new() |> Fund.contribute(5_000)

      assert fund.balance == 5_000
      assert fund.total_contributed == 5_000
      assert fund.contribution_count == 1
    end

    test "accumulates contributions" do
      fund =
        Fund.new()
        |> Fund.contribute(5_000)
        |> Fund.contribute(3_000)

      assert fund.balance == 8_000
      assert fund.total_contributed == 8_000
      assert fund.contribution_count == 2
    end
  end

  describe "draw_down/2" do
    test "full coverage" do
      fund = Fund.new(10_000)
      {fund, covered, remaining} = Fund.draw_down(fund, 5_000)

      assert fund.balance == 5_000
      assert covered == 5_000
      assert remaining == 0
      assert fund.total_drawn == 5_000
      assert fund.drawdown_count == 1
    end

    test "partial coverage" do
      fund = Fund.new(3_000)
      {fund, covered, remaining} = Fund.draw_down(fund, 5_000)

      assert fund.balance == 0
      assert covered == 3_000
      assert remaining == 2_000
    end

    test "empty fund" do
      fund = Fund.new()
      {fund, covered, remaining} = Fund.draw_down(fund, 5_000)

      assert fund.balance == 0
      assert covered == 0
      assert remaining == 5_000
    end
  end

  describe "socialize/2" do
    test "proportional distribution" do
      positions = [
        %{trader_id: "alice", profit: 75_000},
        %{trader_id: "bob", profit: 25_000}
      ]

      shares = Fund.socialize(1_000, positions)

      alice_share = Enum.find(shares, fn {id, _} -> id == "alice" end) |> elem(1)
      bob_share = Enum.find(shares, fn {id, _} -> id == "bob" end) |> elem(1)

      assert alice_share == 750
      assert bob_share == 250
      assert alice_share + bob_share == 1_000
    end

    test "single trader gets everything" do
      positions = [%{trader_id: "alice", profit: 50_000}]
      shares = Fund.socialize(1_000, positions)

      assert shares == [{"alice", 1_000}]
    end

    test "handles rounding remainder" do
      positions = [
        %{trader_id: "alice", profit: 33_000},
        %{trader_id: "bob", profit: 33_000},
        %{trader_id: "carol", profit: 34_000}
      ]

      shares = Fund.socialize(100, positions)
      total = Enum.reduce(shares, 0, fn {_, s}, acc -> acc + s end)

      # Should distribute all 100, even with rounding
      assert total == 100
    end

    test "empty positions list" do
      assert Fund.socialize(1_000, []) == []
    end

    test "non-profitable entries are excluded, never credited" do
      positions = [
        %{trader_id: "winner", profit: 5_000},
        %{trader_id: "loser", profit: -1_000},
        %{trader_id: "flat", profit: 0}
      ]

      # Pre-fix the negative entry received a NEGATIVE share (a
      # credit) and the winner was over-clawed beyond the deficit.
      assert Fund.socialize(1_000, positions) == [{"winner", 1_000}]
    end
  end

  describe "record_socialized/2" do
    test "tracks socialized losses" do
      fund = Fund.new() |> Fund.record_socialized(5_000)
      assert fund.total_socialized == 5_000
    end
  end

  describe "solvent?/1" do
    test "solvent with balance" do
      assert Fund.solvent?(Fund.new(1)) == true
    end

    test "insolvent when empty" do
      assert Fund.solvent?(Fund.new()) == false
    end
  end

  describe "can_cover?/2" do
    test "can cover smaller deficit" do
      assert Fund.can_cover?(Fund.new(10_000), 5_000) == true
    end

    test "can cover exact deficit" do
      assert Fund.can_cover?(Fund.new(5_000), 5_000) == true
    end

    test "cannot cover larger deficit" do
      assert Fund.can_cover?(Fund.new(3_000), 5_000) == false
    end
  end
end
