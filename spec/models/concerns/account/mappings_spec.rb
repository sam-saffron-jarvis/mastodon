# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Account, 'preloaded relationship policies' do
  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:remote_account) }

  it 'keeps directional follows, blocks, mute preferences and exact domain matches', :aggregate_failures do
    account.follow!(target, reblogs: false, notify: true, languages: %w(en fr))
    target.block!(account)
    account.mute!(target, notifications: false)
    account.block_domain!(target.domain)
    another_target = Fabricate(:remote_account)
    account.block!(another_target)

    expect(account.relations_map([target.id, another_target.id, target.id], [target.domain, another_target.domain])).to eq(
      following: { target.id => { reblogs: false, notify: true, languages: %w(en fr) } },
      blocked_by: { target.id => true },
      blocking: { another_target.id => true },
      muting: { target.id => { expires_at: nil, notifications: false } },
      domain_blocking_by_domain: { target.domain => true }
    )
  end

  it 'never treats an author outside a preload as proof there is no incoming block' do
    unseen = Fabricate(:account)
    unseen.block!(account)
    account.preload_relations!([target.id.to_s])

    expect(statement_dispatches { expect(account.blocked_by?(target)).to be(false) }).to eq(0)
    expect(account.blocked_by?(unseen)).to be(true)
  end

  it 'returns only following and incoming blocks for the restricted preload' do
    account.follow!(target)
    target.block!(account)
    account.block_domain!(target.domain)

    maps = account.relations_map([target.id], [target.domain], skip_blocking_and_muting: true)

    expect(maps).to eq(following: { target.id => { reblogs: true, notify: false, languages: nil } }, blocked_by: { target.id => true })
  end

  it 'does not read the database for an empty preload or for policy misses against it' do
    account.follow!(target)
    account.block!(target)

    expect(statement_dispatches { account.preload_relations!([], []) }).to eq(0)
    expect(statement_dispatches do
      expect(account.following?(target)).to be false
      expect(account.blocking?(target)).to be false
    end).to eq(0)
  end

  it 'loads domains independently of account IDs' do
    account.block_domain!(target.domain)

    account.preload_relations!([], [target.domain])

    expect(statement_dispatches { expect(account.domain_blocking?(target.domain)).to be true }).to eq(0)
  end
end
