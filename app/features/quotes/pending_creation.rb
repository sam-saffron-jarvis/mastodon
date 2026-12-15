# frozen_string_literal: true

module Quotes::PendingCreation
  def self.call(status, target)
    quote = Quotes::Draft.attach(status, target)
    # The new status, its children, and the pending quote must commit together.
    # Access and acceptance belong to subsequent phases and must not retry this one.
    status.save_pending_quote!
    quote
  end
end
