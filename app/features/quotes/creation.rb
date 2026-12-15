# frozen_string_literal: true

module Quotes::Creation
  def self.finish!(status, quote)
    quote.ensure_quoted_access

    # A relationship change after creation authorization can prevent local
    # acceptance, but does not undo the pending quote or suppress the post.
    target = quote.quoted_status
    quote.accept! if target.local? && StatusPolicy.new(status.account, target).quote?

    Antispam.new(status).local_preflight_check!
    Quotes::FinalSave.call(status)
  end
end
