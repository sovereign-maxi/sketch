defmodule Sketch.BreakerTest do
  use ExUnit.Case, async: true

  alias Sketch.Breaker

  @market "BTCUSD"
  @now ~U[2026-01-01 12:00:00Z]

  describe "new/0 and new_market/0" do
    test "new returns empty state" do
      assert Breaker.new() == %{}
    end

    test "new_market returns closed state" do
      ms = Breaker.new_market()
      assert ms.breaker_state == :closed
      assert ms.active_triggers == []
      assert ms.tripped_at == nil
    end
  end

  describe "record_price/4" do
    test "no spike on small move" do
      state = Breaker.new()

      {state, effect} =
        Breaker.record_price(state, @market, Decimal.new("100000"), now: @now)

      assert effect == [:ok]

      {state, effect} =
        Breaker.record_price(
          state,
          @market,
          Decimal.new("101000"),
          now: DateTime.add(@now, 60, :second)
        )

      assert effect == [:ok]
      assert Breaker.trading_allowed?(state, @market) == true
    end

    test "trips on >10% spike" do
      state = Breaker.new()

      {state, _} =
        Breaker.record_price(state, @market, Decimal.new("100000"), now: @now)

      {state, effect} =
        Breaker.record_price(
          state,
          @market,
          Decimal.new("112000"),
          now: DateTime.add(@now, 60, :second)
        )

      assert effect == [:trip]
      assert Breaker.trading_allowed?(state, @market) == false
      assert Breaker.closes_only?(state, @market) == true
    end

    test "prunes old history" do
      state = Breaker.new()

      # Add price 6 minutes ago
      old_time = DateTime.add(@now, -360, :second)
      {state, _} = Breaker.record_price(state, @market, Decimal.new("100000"), now: old_time)

      # Add current price - old one should be pruned, so no spike
      {_state, effect} =
        Breaker.record_price(state, @market, Decimal.new("112000"), now: @now)

      # Only one price point after pruning, so no spike detection possible
      assert effect == [:ok]
    end
  end

  describe "record_liquidation/3" do
    test "no cascade below threshold" do
      state = Breaker.new()

      {state, effect} = Breaker.record_liquidation(state, @market, now: @now)
      assert effect == [:ok]
      assert Breaker.trading_allowed?(state, @market) == true

      # Add 98 more (99 total, below 100 threshold)
      state =
        Enum.reduce(1..98, state, fn i, acc ->
          {new_state, _} =
            Breaker.record_liquidation(acc, @market, now: DateTime.add(@now, i, :second))

          new_state
        end)

      assert Breaker.trading_allowed?(state, @market) == true
    end

    test "trips on cascade (100+ liquidations in 1 minute)" do
      state = Breaker.new()

      # All within the same second to avoid pruning
      state =
        Enum.reduce(0..99, state, fn _i, acc ->
          {new_state, _} = Breaker.record_liquidation(acc, @market, now: @now)
          new_state
        end)

      assert Breaker.trading_allowed?(state, @market) == false
    end

    test "prunes old liquidations" do
      state = Breaker.new()

      # Add 99 liquidations 2 minutes ago
      old_time = DateTime.add(@now, -120, :second)

      state =
        Enum.reduce(0..98, state, fn i, acc ->
          {new_state, _} =
            Breaker.record_liquidation(acc, @market, now: DateTime.add(old_time, i, :second))

          new_state
        end)

      # Add one now - old ones should be pruned
      {state, effect} = Breaker.record_liquidation(state, @market, now: @now)
      assert effect == [:ok]
      assert Breaker.trading_allowed?(state, @market) == true
    end
  end

  describe "record_oracle_failure/2" do
    test "trips on 3 consecutive failures" do
      state = Breaker.new()

      {state, [:ok]} = Breaker.record_oracle_failure(state, @market)
      {state, [:ok]} = Breaker.record_oracle_failure(state, @market)
      {state, [:trip]} = Breaker.record_oracle_failure(state, @market)

      assert Breaker.trading_allowed?(state, @market) == false
    end

    test "does not trip below threshold" do
      state = Breaker.new()

      {state, [:ok]} = Breaker.record_oracle_failure(state, @market)
      {state, [:ok]} = Breaker.record_oracle_failure(state, @market)

      assert Breaker.trading_allowed?(state, @market) == true
    end
  end

  describe "record_oracle_recovery/2" do
    test "resets failure count" do
      state = Breaker.new()

      {state, _} = Breaker.record_oracle_failure(state, @market)
      {state, _} = Breaker.record_oracle_failure(state, @market)
      state = Breaker.record_oracle_recovery(state, @market)

      # Should be able to take 3 more failures before tripping
      {state, [:ok]} = Breaker.record_oracle_failure(state, @market)
      {state, [:ok]} = Breaker.record_oracle_failure(state, @market)
      assert Breaker.trading_allowed?(state, @market) == true
    end

    test "clears oracle trigger and recovers" do
      state = Breaker.new()

      # Trip via oracle failures
      {state, _} = Breaker.record_oracle_failure(state, @market)
      {state, _} = Breaker.record_oracle_failure(state, @market)
      {state, [:trip]} = Breaker.record_oracle_failure(state, @market)
      assert Breaker.trading_allowed?(state, @market) == false

      # Recovery clears trigger -> if no other triggers, resets breaker
      state = Breaker.record_oracle_recovery(state, @market)
      assert Breaker.trading_allowed?(state, @market) == true
    end
  end

  describe "trip/4 and reset/2" do
    test "manual trip" do
      state = Breaker.new()
      state = Breaker.trip(state, @market, :price_spike, now: @now)

      assert Breaker.trading_allowed?(state, @market) == false
      assert Breaker.closes_only?(state, @market) == true

      ms = Map.get(state, @market)
      assert ms.tripped_at == @now
      assert :price_spike in ms.active_triggers
    end

    test "manual reset" do
      state = Breaker.new()
      state = Breaker.trip(state, @market, :price_spike, now: @now)
      state = Breaker.reset(state, @market)

      assert Breaker.trading_allowed?(state, @market) == true
      ms = Map.get(state, @market)
      assert ms.active_triggers == []
      assert ms.tripped_at == nil
    end

    test "multiple triggers accumulate" do
      state = Breaker.new()
      state = Breaker.trip(state, @market, :price_spike, now: @now)
      state = Breaker.trip(state, @market, :oracle_failure, now: @now)

      ms = Map.get(state, @market)
      assert :price_spike in ms.active_triggers
      assert :oracle_failure in ms.active_triggers
      # tripped_at should be from first trip
      assert ms.tripped_at == @now
    end
  end

  describe "attempt_recovery/2" do
    test "recovers when all conditions clear" do
      state = Breaker.new()
      state = Breaker.trip(state, @market, :oracle_failure, now: @now)

      # Clear the oracle failures manually (as if recovery happened)
      state = put_in(state[@market][:oracle_failures], 0)

      {state, result} = Breaker.attempt_recovery(state, @market)
      assert result == :recovered
      assert Breaker.trading_allowed?(state, @market) == true
    end

    test "stays tripped when conditions persist" do
      state = Breaker.new()

      # Trip via oracle and set failure count
      state = Breaker.trip(state, @market, :oracle_failure, now: @now)
      state = put_in(state[@market][:oracle_failures], 5)

      {_state, result} = Breaker.attempt_recovery(state, @market)
      assert result == :still_tripped
    end

    test "already closed returns recovered" do
      state = Breaker.new()
      {_state, result} = Breaker.attempt_recovery(state, @market)
      assert result == :recovered
    end

    test "stale price window doesn't block recovery" do
      state = Breaker.new()

      # Trip on a 20% price spike at @now.
      {state, [:ok]} = Breaker.record_price(state, @market, Decimal.new("100"), now: @now)
      {state, [:trip]} = Breaker.record_price(state, @market, Decimal.new("120"), now: @now)
      assert Breaker.trading_allowed?(state, @market) == false

      # Six minutes later with no new prices, the spike has aged out
      # of the window — recovery prunes against `now` rather than
      # waiting for a record_price call a halted market never gets.
      later = DateTime.add(@now, 360, :second)
      {state, result} = Breaker.attempt_recovery(state, @market, now: later)

      assert result == :recovered
      assert Breaker.trading_allowed?(state, @market) == true
    end
  end

  describe "trading_allowed?/2 and closes_only?/2" do
    test "untracked market defaults to allowed" do
      state = Breaker.new()
      assert Breaker.trading_allowed?(state, "UNKNOWN") == true
      assert Breaker.closes_only?(state, "UNKNOWN") == false
    end
  end

  describe "per-market isolation" do
    test "tripping one market doesn't affect another" do
      state = Breaker.new()
      state = Breaker.trip(state, "BTCUSD", :price_spike, now: @now)

      assert Breaker.trading_allowed?(state, "BTCUSD") == false
      assert Breaker.trading_allowed?(state, "ETHUSD") == true
    end
  end
end
