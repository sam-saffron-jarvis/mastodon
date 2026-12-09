# frozen_string_literal: true

require 'rails_helper'

RSpec.describe HomeStatusRenderReads do
  describe 'feature approval follows' do
    let(:viewer) { Fabricate(:account) }
    let(:author) { Fabricate(:account, domain: 'remote.test', feature_approval_policy: policy) }
    let(:policy) { (InteractionPolicy::POLICY_FLAGS[:followers] << 16) | InteractionPolicy::POLICY_FLAGS[:following] }

    it 'keeps follows directional and caches a negative result until a write invalidates it', :aggregate_failures do
      reverse = Fabricate(:follow, account: author, target_account: viewer)
      labels = capture_notifications('sql.qsql') do
        Follow.cache do
          2.times { expect(author.feature_policy_for_account(viewer, follow_source: described_class)).to eq(:manual) }
          reverse.delete
          expect(author.feature_policy_for_account(viewer, follow_source: described_class)).to eq(:denied)
          Fabricate(:follow, account: viewer, target_account: author)
          expect(author.feature_policy_for_account(viewer, follow_source: described_class)).to eq(:automatic)
        end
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
    it 'reads the renderer’s visible role and shares the query cache without reusing a hydrated auth role', :aggregate_failures do
      everyone = UserRole.everyone
      everyone.update!(highlighted: true)

      events = capture_notifications('sql.qsql') do
        UserRole.cache do
          expect(described_class.everyone_role).to be_highlighted
          expect(described_class.everyone_role).to be_highlighted
          everyone.update!(highlighted: false)
          expect(described_class.everyone_role).to_not be_highlighted
        end
      end

      expect(events.map { |event| event.payload[:label] }).to eq(['NativeApiAuthQueries::FindEveryone'] * 2)
    end

    it 'creates a missing Everyone through the stock model without a second find or native insert', :aggregate_failures do
      UserRole.where(id: UserRole::EVERYONE_ROLE_ID).delete_all
      expect(UserRole).to receive(:create!).with(id: UserRole::EVERYONE_ROLE_ID, permissions: UserRole::Flags::DEFAULT).and_call_original
      expect(UserRole).to_not receive(:everyone)
      expect(HomeTimelineDatabase).to_not receive(:insert_everyone)

      role = described_class.everyone_role

      expect(role).to be_persisted
      expect(role.position).to eq(UserRole::NOBODY_POSITION)
    end
  end
end
