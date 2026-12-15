# frozen_string_literal: true

module Quotes::FinalSave
  def self.call(status)
    Status.write do
      # Sample the owned poll during the final save, before distribution. A
      # missing poll is also a snapshot: dispatch and rendering use this object.
      status.poll
      status.finalize_quote!
    end
  end
end
