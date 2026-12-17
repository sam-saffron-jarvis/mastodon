# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountSuggestions::FaspSource, 'recommendation eligibility', feature: :fasp do
  let(:account) { Fabricate(:account) }

  it 'recommends only eligible candidates from the provider', :aggregate_failures do
    eligible = Fabricate(:remote_account)
    blocked = Fabricate(:remote_account)
    blocking = Fabricate(:remote_account)
    muted = Fabricate(:remote_account)
    blocked_domain = Fabricate(:remote_account, domain: 'blocked.host')
    dismissed = Fabricate(:remote_account)
    pending = Fabricate(:remote_account)
    followed = Fabricate(:remote_account)
    moved = Fabricate(:remote_account, moved_to_account: eligible)
    silenced = Fabricate(:remote_account, silenced: true)
    undiscoverable = Fabricate(:remote_account, discoverable: false)
    memorial = Fabricate(:remote_account, memorial: true)
    deleted = Fabricate(:remote_account, requested_deletion: true)
    suspended = Fabricate(:remote_account, suspended: true)
    unapproved = Fabricate(:user)
    unapproved.update_columns(approved: false)
    account.block!(blocked)
    blocking.block!(account)
    account.mute!(muted)
    account.block_domain!(blocked_domain.domain)
    AccountSuggestions.new(account).remove(dismissed.id)
    account.request_follow!(pending)
    account.follow!(followed)

    non_candidates = [account, blocked, blocking, muted, blocked_domain, dismissed, pending, followed, moved, silenced, undiscoverable, memorial, deleted, suspended, unapproved.account]
    [eligible, *non_candidates].each do |recommended_account|
      Fasp::FollowRecommendation.create!(requesting_account: account, recommended_account:)
    end

    expect(described_class.new.get(account, limit: 40)).to eq([[eligible.id, :fasp]])
    expect(described_class.new.get(account, limit: 0)).to be_empty
  end
end
