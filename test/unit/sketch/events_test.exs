defmodule Sketch.EventsTest do
  use ExUnit.Case, async: true

  alias Sketch.Events.{
    CircuitBreakerRecovered,
    CircuitBreakerTripped,
    LimitExceeded,
    LiquidationExecuted,
    StakeWarning
  }

  describe "CircuitBreakerTripped" do
    test "creates struct with required fields" do
      now = DateTime.utc_now()

      event = %CircuitBreakerTripped{
        market: "BTCUSD",
        reason: :price_spike,
        trigger_value: 12.5,
        threshold: 10.0,
        timestamp: now
      }

      assert event.market == "BTCUSD"
      assert event.reason == :price_spike
      assert event.trigger_value == 12.5
      assert event.threshold == 10.0
      assert event.timestamp == now
    end

    test "enforces required keys" do
      assert_raise ArgumentError, fn ->
        struct!(CircuitBreakerTripped, [])
      end
    end
  end

  describe "CircuitBreakerRecovered" do
    test "creates struct with duration" do
      now = DateTime.utc_now()
      tripped_at = DateTime.add(now, -300, :second)

      event = %CircuitBreakerRecovered{
        market: "BTCUSD",
        tripped_at: tripped_at,
        duration_seconds: 300,
        timestamp: now
      }

      assert event.duration_seconds == 300
      assert event.tripped_at == tripped_at
    end
  end

  describe "StakeWarning" do
    test "creates struct with position details" do
      now = DateTime.utc_now()

      event = %StakeWarning{
        position_id: "pos_123",
        trader_id: "trader_abc",
        stake_ratio: 1.2,
        timestamp: now
      }

      assert event.position_id == "pos_123"
      assert event.trader_id == "trader_abc"
      assert event.stake_ratio == 1.2
    end
  end

  describe "LimitExceeded" do
    test "creates struct with limit details" do
      now = DateTime.utc_now()

      event = %LimitExceeded{
        trader_id: "trader_abc",
        limit_type: :max_leverage_exceeded,
        attempted_value: 2000,
        max_allowed: 1000,
        timestamp: now
      }

      assert event.limit_type == :max_leverage_exceeded
      assert event.attempted_value == 2000
      assert event.max_allowed == 1000
    end
  end

  describe "LiquidationExecuted" do
    test "creates struct with settlement details" do
      now = DateTime.utc_now()

      event = %LiquidationExecuted{
        position_id: "pos_123",
        trader_id: "trader_abc",
        side: :long,
        stake: 100_000,
        skim: 2_000,
        timestamp: now
      }

      assert event.side == :long
      assert event.stake == 100_000
      assert event.skim == 2_000
    end
  end
end
