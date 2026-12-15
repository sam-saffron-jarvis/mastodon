# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DeleteMuteWorker do
  let(:worker) { described_class.new }
  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:account) }

  it 'removes an expired mute and restores the followed account to home and list feeds', :aggregate_failures do
    account.follow!(target)
    list = Lists::List.create!(account, title: 'Restored')
    Lists::Membership.create!(list:, account: target)
    mute = Fabricate(:mute, account:, target_account: target, expires_at: 1.day.ago)

    worker.perform(mute.id)
    worker.perform(mute.id)

    expect(account).not_to be_muting(target)
    expect(MergeWorker).to have_enqueued_sidekiq_job(target.id, account.id, 'home').once
    expect(MergeWorker).to have_enqueued_sidekiq_job(target.id, list.id, 'list').once
  end

  it 'accepts a singleton array job argument without merging an unfollowed account', :aggregate_failures do
    mute = Fabricate(:mute, account:, target_account: target, expires_at: 1.day.ago)

    worker.perform([mute.id])

    expect(account).not_to be_muting(target)
    expect(MergeWorker).not_to have_enqueued_sidekiq_job
  end

  it 'does not remove a renewed mute when an earlier expiration job runs', :aggregate_failures do
    mute = Fabricate(:mute, account:, target_account: target, expires_at: 1.day.ago)
    renewed = account.mute!(target, duration: 300)
    expect(renewed.id).to eq(mute.id)

    worker.perform(mute.id)

    expect(account).to be_muting(target)
    expect(MergeWorker).not_to have_enqueued_sidekiq_job
  end

  it 'does not remove an expired replacement when a stale job names a nonexistent mute', :aggregate_failures do
    old_mute = Fabricate(:mute, account:, target_account: target, expires_at: 2.days.ago)
    account.unmute!(target)
    replacement = Fabricate(:mute, account:, target_account: target, expires_at: 1.day.ago)
    expect(replacement.id).not_to eq(old_mute.id)

    worker.perform(old_mute.id)

    expect(account).to be_muting(target)
    expect(MergeWorker).not_to have_enqueued_sidekiq_job
  end
end
