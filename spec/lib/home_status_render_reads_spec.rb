# frozen_string_literal: true

require 'rails_helper'

RSpec.describe HomeStatusRenderReads do
  describe 'feature approval follows' do
    let(:viewer) { Fabricate(:account) }
    let(:author) { Fabricate(:account, domain: 'remote.test', feature_approval_policy: policy) }
    let(:policy) { (InteractionPolicy::POLICY_FLAGS[:followers] << 16) | InteractionPolicy::POLICY_FLAGS[:following] }

    it 'keeps follows directional and reuses negative results only within one render', :aggregate_failures do
      reverse = Fabricate(:follow, account: author, target_account: viewer)
      labels = capture_notifications('sql.qsql') do
        page = described_class::Page.new
        2.times { expect(author.feature_policy_for_account(viewer, follow_source: page)).to eq(:manual) }
        reverse.delete
        expect(author.feature_policy_for_account(viewer, follow_source: described_class::Page.new)).to eq(:denied)
        Fabricate(:follow, account: viewer, target_account: author)
        expect(author.feature_policy_for_account(viewer, follow_source: described_class::Page.new)).to eq(:automatic)
      end.map { |event| event.payload[:label] }

      expect(labels.count('HomeStatusPageQueries::Follows')).to eq(5)
    end

    it 'keeps the quote presenter’s viewer-side snapshot ahead of a fresh follow lookup' do
      Fabricate(:follow, account: viewer, target_account: author)
      viewer.use_preloaded_relations!(following: {})
      expect(described_class).to receive(:following?).with(author, viewer).once.and_call_original

      expect(author.feature_policy_for_account(viewer, follow_source: described_class)).to eq(:denied)
    end
  end

  describe '.everyone_role' do
    it 'reads the renderer’s visible role and shares it only within the rendered page', :aggregate_failures do
      everyone = UserRole.everyone
      everyone.update!(highlighted: true)

      events = capture_notifications('sql.qsql') do
        page = described_class::Page.new
        expect(page.everyone_role).to be_highlighted
        expect(page.everyone_role).to be_highlighted
        everyone.update!(highlighted: false)
        expect(described_class::Page.new.everyone_role).to_not be_highlighted
      end

      expect(events.count { |event| event.payload[:label] == 'NativeApiAuthQueries::FindEveryone' }).to eq(2)
    end

    it 'creates a missing Everyone through the conflict-safe model write', :aggregate_failures do
      UserRole.where(id: UserRole::EVERYONE_ROLE_ID).delete_all
      expect(UserRoleQueries::EnsureEveryone).to receive(:call).once.and_call_original
      expect(HomeTimelineDatabase).not_to receive(:insert_everyone)

      role = described_class::Page.new.everyone_role

      expect(role.id).to eq(UserRole::EVERYONE_ROLE_ID)
      expect(UserRole.find(role.id).permissions).to eq(UserRole::Flags::DEFAULT)
      expect(role).to be_persisted
      expect(role.position).to eq(UserRole::NOBODY_POSITION)
    end
  end
end
