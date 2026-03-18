defmodule Sketch.Events do
  @moduledoc """
  Risk event structs.

  These are value objects returned by Sketch functions to signal risk management
  actions. The parent application decides how to publish/persist them.
  """

  defmodule CircuitBreakerTripped do
    @moduledoc "Emitted when the circuit breaker trips due to abnormal market conditions."

    @enforce_keys [:market, :reason, :timestamp]
    defstruct [
      :market,
      :reason,
      :trigger_value,
      :threshold,
      :timestamp
    ]

    @type t :: %__MODULE__{
            market: String.t(),
            reason: :price_spike | :liquidation_cascade | :oracle_failure,
            trigger_value: float() | nil,
            threshold: float() | nil,
            timestamp: DateTime.t()
          }
  end

  defmodule CircuitBreakerRecovered do
    @moduledoc "Emitted when the circuit breaker recovers and trading can resume."

    @enforce_keys [:market, :timestamp]
    defstruct [
      :market,
      :tripped_at,
      :duration_seconds,
      :timestamp
    ]

    @type t :: %__MODULE__{
            market: String.t(),
            tripped_at: DateTime.t() | nil,
            duration_seconds: non_neg_integer() | nil,
            timestamp: DateTime.t()
          }
  end

  defmodule StakeWarning do
    @moduledoc "Emitted when a position's stake ratio approaches liquidation threshold."

    @enforce_keys [:position_id, :trader_id, :stake_ratio, :timestamp]
    defstruct [
      :position_id,
      :trader_id,
      :stake_ratio,
      :timestamp
    ]

    @type t :: %__MODULE__{
            position_id: String.t(),
            trader_id: String.t(),
            stake_ratio: float(),
            timestamp: DateTime.t()
          }
  end

  defmodule LimitExceeded do
    @moduledoc "Emitted when a trader attempts to exceed a risk limit."

    @enforce_keys [:trader_id, :limit_type, :attempted_value, :max_allowed, :timestamp]
    defstruct [
      :trader_id,
      :limit_type,
      :attempted_value,
      :max_allowed,
      :timestamp
    ]

    @type t :: %__MODULE__{
            trader_id: String.t(),
            limit_type: atom(),
            attempted_value: number(),
            max_allowed: number(),
            timestamp: DateTime.t()
          }
  end

  defmodule LiquidationExecuted do
    @moduledoc "Emitted when a liquidation is completed."

    @enforce_keys [:position_id, :trader_id, :side, :stake, :skim, :timestamp]
    defstruct [
      :position_id,
      :trader_id,
      :side,
      :stake,
      :skim,
      :timestamp
    ]

    @type t :: %__MODULE__{
            position_id: String.t(),
            trader_id: String.t(),
            side: :long | :short,
            stake: pos_integer(),
            skim: non_neg_integer(),
            timestamp: DateTime.t()
          }
  end
end
