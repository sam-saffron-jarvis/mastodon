# frozen_string_literal: true

module Quotes::BlockReads
  # Account checks its preloaded relationship map before consulting this
  # source. When it needs a read, sample only the requested direction.
  def self.blocking?(account, target)
    Block.pair(account.id, target.id).present?
  end
end
