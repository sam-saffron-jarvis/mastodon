# frozen_string_literal: true

# These race probes change only the suspension flag between two request reads.
# Return the actual row count so the probe fails if it missed its target.
module AccountInterposition
  def self.suspend(id, at: Time.current)
    ApplicationRecord.with_connection do |connection|
      connection.raw_connection.exec_params('UPDATE accounts SET suspended_at = $1 WHERE id = $2', [at, id]).cmd_tuples
    end
  end
end
