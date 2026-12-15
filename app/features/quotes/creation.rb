# frozen_string_literal: true

module Quotes::Creation
  def self.save_pending!(status, target)
    quote = Quotes::Draft.attach(status, target)
    # The new status, its children, and the pending quote must commit together.
    # Access and acceptance belong to subsequent phases and must not retry this one.
    status.save_pending_quote!
    quote
  end

  def self.finish!(status, quote)
    quote.ensure_quoted_access

    # A relationship change after creation authorization can prevent local
    # acceptance, but does not undo the pending quote or suppress the post.
    target = quote.quoted_status
    quote.accept! if target.local? && StatusPolicy.new(status.account, target).quote?

    Antispam.new(status).local_preflight_check!
    save_final!(status)
  end

  def self.save_final!(status)
    Status.write do
      # Sample the owned poll during the final save, before distribution. A
      # missing poll is also a snapshot: dispatch and rendering use this object.
      status.poll
      status.finalize_quote!
    end
  end
end
