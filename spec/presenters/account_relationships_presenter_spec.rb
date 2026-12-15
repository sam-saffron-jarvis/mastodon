# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountRelationshipsPresenter do
  let(:viewer) { Fabricate(:account) }
  let(:target) { Fabricate(:remote_account) }
  let(:unrelated) { Fabricate(:remote_account, domain: 'unrelated.example') }
  let(:targets) { [target, unrelated] }
  let(:follow_preferences) { { reblogs: false, notify: true, languages: ['fr'] } }
  let(:request_preferences) { { reblogs: true, notify: false, languages: nil } }
  let(:mute_preferences) { { notifications: false, expires_at: nil } }

  before do
    viewer.follow!(target, **follow_preferences)
    target.follow!(viewer)
    viewer.block!(target)
    viewer.mute!(target, notifications: false)
    FollowRequests.create!(account: viewer, target_account: target)
    FollowRequests.create!(account: target, target_account: viewer)
    viewer.block_domain!(target.domain)
  end

  it 'reads real follow and request preferences, directed edges and domain blocks', :aggregate_failures do
    presenter = described_class.new(targets, viewer.id)

    expect(presenter).to have_attributes(
      following: { target.id => follow_preferences }, followed_by: { target.id => true },
      blocking: { target.id => true }, muting: { target.id => mute_preferences },
      requested: { target.id => request_preferences }, requested_by: { target.id => true },
      domain_blocking: { target.id => true, unrelated.id => nil }
    )
  end

  it 'reuses positive and negative cache entries without additional SQL' do
    described_class.new(targets, viewer.id)
    expected = {
      following: { target.id => follow_preferences, unrelated.id => nil },
      followed_by: { target.id => true, unrelated.id => nil },
      blocking: { target.id => true, unrelated.id => nil },
      muting: { target.id => mute_preferences, unrelated.id => nil },
      requested: { target.id => request_preferences, unrelated.id => nil },
      requested_by: { target.id => true, unrelated.id => nil },
      domain_blocking: { target.id => true, unrelated.id => nil },
    }

    expect(statement_dispatches { expect(described_class.new(targets, viewer.id)).to have_attributes(expected) }).to eq(0)
  end

  it 'applies write-response overrides without polluting cold or warm cache entries', :aggregate_failures do
    overrides = {
      following_map: { target.id => nil, unrelated.id => follow_preferences },
      followed_by_map: { target.id => false }, blocking_map: { target.id => false },
      muting_map: { target.id => nil }, requested_map: { target.id => false },
      requested_by_map: { target.id => false }, domain_blocking_map: { target.id => false },
    }

    2.times do
      presenter = described_class.new(targets, viewer.id, **overrides)
      expect(presenter).to have_attributes(
        following: { target.id => nil, unrelated.id => follow_preferences },
        followed_by: include(target.id => false), blocking: include(target.id => false),
        muting: include(target.id => nil), requested: include(target.id => false),
        requested_by: include(target.id => false), domain_blocking: include(target.id => false)
      )
      expect(described_class.new(targets, viewer.id)).to have_attributes(
        following: { target.id => follow_preferences, unrelated.id => nil },
        followed_by: include(target.id => true), blocking: include(target.id => true),
        muting: include(target.id => mute_preferences), requested: include(target.id => request_preferences),
        requested_by: include(target.id => true), domain_blocking: include(target.id => true)
      )
    end
  end
end
