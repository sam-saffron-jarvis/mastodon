# frozen_string_literal: true

module Quotes::Visibility
  # Moderation labels keep the body available for a viewer who can already
  # see the post. Only a failed show policy hides the quoted post altogether.
  def self.filter_state(status, viewer)
    return if viewer && viewer.id == status.account_id
    return 'unauthorized' unless Quotes::Policy.new(viewer, status).show?
    return unless viewer

    if viewer.domain_blocking?(status.account_domain)
      'blocked_domain'
    elsif viewer.blocking?(status.account, source: Quotes::BlockReads)
      'blocked_account'
    elsif viewer.muting?(status.account_id)
      'muted_account'
    end
  end
end
