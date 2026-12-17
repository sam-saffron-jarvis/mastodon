# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Admin::ModerationAction do
  subject(:moderation_action) do
    described_class.new(
      current_account:,
      type:,
      report_id:,
      text:
    )
  end

  let(:current_account) { Fabricate(:admin_user).account }
  let(:target_account) { Fabricate(:account) }
  let(:statuses) { Fabricate.times(2, :status, account: target_account) }
  let(:status_ids) { statuses.map(&:id) }
  let(:report) { Fabricate(:report, target_account:, status_ids:) }
  let(:report_id) { report.id }
  let(:text) { 'test' }

  describe '#save!' do
    context 'when `type` is `delete`' do
      let(:type) { 'delete' }

      it 'discards the statuses' do
        subject.save!

        statuses.each do |status|
          expect(status.reload).to be_discarded
        end
        expect(report.reload).to be_action_taken
      end

      it 'only schedules removal and warning evidence for the reviewed status IDs' do
        added = Fabricate(:status, account: target_account)
        edited_report = Report.find(report.id)
        allow(moderation_action).to receive(:resolve_report!).and_wrap_original do |resolve|
          edited_report.remove_status_evidence!([status_ids.first])
          edited_report.add_status_evidence!([added.id])
          resolve.call
        end
        expect(RemovalWorker).to receive(:push_bulk).with(status_ids).and_call_original

        moderation_action.save!

        expect(report.reload.status_ids).to eq([status_ids.last, added.id])
        expect(moderation_action.warning.status_ids).to match_array(status_ids)
        expect(added.reload).not_to be_discarded
      end

      context 'with attached collections' do
        let(:status_ids) { [] }
        let(:collections) { Fabricate.times(2, :collection, account: target_account) }

        before do
          report.collection_ids = collections.map(&:id)
        end

        it 'deletes the collections and creates an action log' do
          expect { subject.save! }.to change(Collection, :count).by(-2)
            .and change(Admin::ActionLog, :count).by(3)
        end
      end

      context 'with a remote collection' do
        let(:status_ids) { [] }
        let(:collection) { Fabricate(:remote_collection) }
        let(:target_account) { collection.account }

        before do
          report.attach_collection_evidence!(collection.id)
        end

        it 'creates a tombstone' do
          expect { subject.save! }.to change(Tombstone, :count).by(1)

          expect(Tombstone.last.uri).to eq collection.uri
        end
      end
    end

    context 'when `type` is `mark_as_sensitive`' do
      let(:type) { 'mark_as_sensitive' }

      before do
        preview_card = Fabricate(:preview_card)
        statuses.each do |status|
          PreviewCardsStatus.attach!(status:, preview_card:)
        end
      end

      it 'marks the statuses as sensitive' do
        subject.save!

        statuses.each do |status|
          expect(status.reload).to be_sensitive
        end
        expect(report.reload).to be_action_taken
      end

      context 'with remote statuses' do
        let(:target_account) { Fabricate(:remote_account) }

        it 'does not mark a remote post reassigned after the review snapshot' do
          moved, kept = statuses
          replacement = Fabricate(:remote_account)
          allow(ReportEvidence).to receive(:for_review).and_wrap_original do |review, ids|
            rows = review.call(ids)
            StatusFixture.write_row(moved, account_id: replacement.id)
            rows
          end

          subject.save!

          expect(moved.reload).not_to be_sensitive
          expect(kept.reload).to be_sensitive
        end

        it 'marks the statuses sensitive without creating local edits' do
          expect { subject.save! }.to_not change { statuses.sum { |status| status.reload.edits.size } }

          statuses.each do |status|
            expect(status.reload).to be_sensitive
          end
          expect(report.reload).to be_action_taken
        end
      end

      context 'with attached collections' do
        let(:status_ids) { [] }
        let(:collections) { Fabricate.times(2, :collection, account: target_account) }

        before do
          report.collection_ids = collections.map(&:id)
        end

        it 'marks the collections as sensitive' do
          subject.save!

          collections.each do |collection|
            expect(collection.reload).to be_sensitive
          end
          expect(report.reload).to be_action_taken
        end
      end
    end
  end
end
