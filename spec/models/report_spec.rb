# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Report do
  describe '#attach_collection_evidence!' do
    it 'keeps one link for the same report and collection without touching another report’s evidence' do
      report = Fabricate(:report)
      other_report = Fabricate(:report)
      collection = Fabricate(:collection, account: report.target_account)
      other_collection = Fabricate(:collection, account: other_report.target_account)
      other_report.attach_collection_evidence!(other_collection.id)

      2.times { report.attach_collection_evidence!(collection.id) }

      expect(report.reload.collection_ids).to eq([collection.id])
      expect(other_report.reload.collection_ids).to eq([other_collection.id])
    end
  end

  describe 'collection evidence batches' do
    it 'creates links in submitted order, including repeated IDs, in one write' do
      target = Fabricate(:account)
      first, second = Fabricate.times(2, :collection, account: target)
      report = Fabricate.build(:report, target_account: target, collection_ids: [second.id, first.id, second.id])

      writes = capture_notifications('sql.qsql') { report.save! }

      expect(writes.count { |event| event.payload[:label] == 'CollectionReportQueries::Insert' }).to eq(1)
      expect(report.reload.collection_ids).to eq([second.id, first.id, second.id])
    end

    it 'rolls back the report when any collection link cannot be inserted' do
      target = Fabricate(:account)
      collection = Fabricate(:collection, account: target)
      report = Fabricate.build(:report, target_account: target, collection_ids: [collection.id, -1])

      expect { report.save! }.to raise_error(Mastodon::Persistence::InvalidForeignKey)
      expect(described_class.targeting_account(target.id)).to be_empty
      expect(report).to be_new_record
    end

    it 'removes all matching links in one write without editing other reports' do
      target = Fabricate(:account)
      first, second = Fabricate.times(2, :collection, account: target)
      report = Fabricate(:report, target_account: target, collection_ids: [first.id, second.id, first.id])
      other_report = Fabricate(:report, target_account: target, collection_ids: [first.id])

      writes = capture_notifications('sql.qsql') { report.remove_collection_evidence!([first.id]) }

      expect(writes.count { |event| event.payload[:label] == 'CollectionReportQueries::Delete' }).to eq(1)
      expect(report.reload.collection_ids).to eq([second.id])
      expect(other_report.reload.collection_ids).to eq([first.id])
    end
  end

  describe 'statuses' do
    it 'returns the statuses for the report' do
      status = Fabricate(:status)
      _other = Fabricate(:status)
      report = Fabricate(:report, status_ids: [status.id])

      expect(report.statuses).to eq [status]
    end
  end

  describe 'media_attachments_count' do
    it 'returns count of media attachments in statuses' do
      status1 = Fabricate(:status, ordered_media_attachment_ids: [1, 2])
      status2 = Fabricate(:status, ordered_media_attachment_ids: [5])
      report  = Fabricate(:report, status_ids: [status1.id, status2.id])

      expect(report.media_attachments_count).to eq 3
    end
  end

  describe 'assign_to_self!' do
    subject { report.assigned_account_id }

    let(:report) { Fabricate(:report, assigned_account_id: original_account) }
    let(:original_account) { Fabricate(:account) }
    let(:current_account) { Fabricate(:account) }

    before do
      report.assign_to_self!(current_account)
    end

    it 'assigns to a given account' do
      expect(subject).to eq current_account.id
    end
  end

  describe 'unassign!' do
    subject { report.assigned_account_id }

    let(:report) { Fabricate(:report, assigned_account_id: account.id) }
    let(:account) { Fabricate(:account) }

    before do
      report.unassign!
    end

    it 'unassigns' do
      expect(subject).to be_nil
    end
  end

  describe 'resolve!' do
    subject(:report) { Fabricate(:report, action_taken_at: nil, action_taken_by_account_id: nil) }

    let(:acting_account) { Fabricate(:account) }

    before do
      report.resolve!(acting_account)
    end

    it 'records action taken' do
      expect(report.action_taken?).to be true
      expect(report.action_taken_by_account_id).to eq acting_account.id
    end
  end

  describe 'unresolve!' do
    subject(:report) { Fabricate(:report, action_taken_at: Time.now.utc, action_taken_by_account_id: acting_account.id) }

    let(:acting_account) { Fabricate(:account) }

    before do
      report.unresolve!
    end

    it 'unresolves' do
      expect(report.action_taken?).to be false
      expect(report.action_taken_by_account_id).to be_nil
    end
  end

  describe 'unresolved?' do
    subject { report.unresolved? }

    let(:report) { Fabricate(:report, action_taken_at: action_taken) }

    context 'when action is taken' do
      let(:action_taken) { Time.now.utc }

      it { is_expected.to be false }
    end

    context 'when action not is taken' do
      let(:action_taken) { nil }

      it { is_expected.to be true }
    end
  end

  describe 'history' do
    subject(:action_logs) { report.history }

    let(:report) { Fabricate(:report, target_account_id: target_account.id, status_ids: [status.id]) }
    let(:target_account) { Fabricate(:account) }
    let(:status) { Fabricate(:status) }
    let(:account_warning) { Fabricate(:account_warning, report_id: report.id) }

    let!(:matched_type_account_warning) { Fabricate(:action_log, target_type: 'AccountWarning', target_id: account_warning.id) }
    let!(:matched_type_account) { Fabricate(:action_log, target_type: 'Account', target_id: report.target_account_id) }
    let!(:matched_type_report) { Fabricate(:action_log, target_type: 'Report', target_id: report.id) }
    let!(:matched_type_status) { Fabricate(:action_log, target_type: 'Status', target_id: status.id) }

    let!(:unmatched_type_account_warning) { Fabricate(:action_log, target_type: 'AccountWarning') }
    let!(:unmatched_type_account) { Fabricate(:action_log, target_type: 'Account') }
    let!(:unmatched_type_report) { Fabricate(:action_log, target_type: 'Report') }
    let!(:unmatched_type_status) { Fabricate(:action_log, target_type: 'Status') }

    it 'returns expected logs' do
      expect(action_logs)
        .to have_attributes(count: 4)
        .and include(matched_type_account_warning)
        .and include(matched_type_account)
        .and include(matched_type_report)
        .and include(matched_type_status)
        .and not_include(unmatched_type_account_warning)
        .and not_include(unmatched_type_account)
        .and not_include(unmatched_type_report)
        .and not_include(unmatched_type_status)
    end
  end

  describe '#unresolved_siblings?' do
    subject { Fabricate :report }

    context 'when the target account has other unresolved reports' do
      before { Fabricate :report, action_taken_at: nil, target_account: subject.target_account }

      it { is_expected.to be_unresolved_siblings }
    end

    context 'when the target account has a resolved report' do
      before { Fabricate :report, action_taken_at: 3.days.ago, target_account: subject.target_account }

      it { is_expected.to_not be_unresolved_siblings }
    end

    context 'when the target account has no other reports' do
      before { described_class.targeting_account(subject.target_account_id).each(&:destroy) }

      it { is_expected.to_not be_unresolved_siblings }
    end
  end

  describe 'Delegations' do
    it { is_expected.to delegate_method(:local?).to(:account) }
  end

  describe 'Validations' do
    let(:remote_account) { Fabricate(:account, domain: 'example.com', protocol: :activitypub, inbox_url: 'http://example.com/inbox') }

    it 'is invalid if comment is longer than character limit and reporter is local' do
      report = Fabricate.build(:report)

      expect(report).to_not allow_value(comment_over_limit).for(:comment)
    end

    it 'is valid if comment is longer than character limit and reporter is not local' do
      report = Fabricate.build(:report, account: remote_account, comment: comment_over_limit)
      expect(report.valid?).to be true
    end

    it 'checks the referenced rules once when saving a valid report' do
      rule = Fabricate(:rule)
      report = Fabricate.build(:report, category: :violation, rule_ids: [rule.id])

      queries = capture_notifications('sql.qsql') { expect(report.save).to be true }

      expect(queries.count { |event| event.payload[:label] == 'RuleQueries::CountReferenced' }).to eq(1)
    end

    it 'is invalid if it references invalid rules' do
      report = Fabricate.build(:report, category: :violation)

      expect(report).to_not allow_value([-1]).for(:rule_ids)
    end

    it 'is invalid if it references rules but category is not "violation"' do
      rule = Fabricate(:rule)
      report = Fabricate.build(:report, category: :spam)

      expect(report).to_not allow_value(rule.id).for(:rule_ids)
    end

    def comment_over_limit
      'a' * described_class::COMMENT_SIZE_LIMIT * 2
    end
  end

  describe '#statuses_for_review' do
    it 'loads known evidence newest first, including discarded and non-public posts' do
      private_status = Fabricate(:status, visibility: :private)
      discarded_status = Fabricate(:status)
      discarded_status.discard!
      report = Fabricate(:report, status_ids: [private_status.id, -1, discarded_status.id, private_status.id])

      expect(report.statuses_for_review).to eq [discarded_status, private_status]
    end
  end

  describe '#media_attachments_count with mixed storage' do
    it 'uses stored order lengths and counts legacy attachments only when order is absent' do
      legacy_status = Fabricate(:status, ordered_media_attachment_ids: nil)
      ordered_status = Fabricate(:status, ordered_media_attachment_ids: [1, 2])
      empty_status = Fabricate(:status, ordered_media_attachment_ids: [])
      [legacy_status, ordered_status, empty_status].each do |status|
        Fabricate(:media_attachment, account: status.account, status_id: status.id)
      end
      report = Fabricate(:report, status_ids: [legacy_status.id, ordered_status.id, empty_status.id, -1])

      expect(report.media_attachments_count).to eq 3
    end
  end

  context 'with the standalone writer', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'commits report links and emits a reason webhook only after the owning transaction commits' do
      reporter = Fabricate(:account)
      target = Fabricate(:account)
      first, second = Fabricate.times(2, :collection, account: target)
      rule = Fabricate(:rule)

      with_standalone_writer do |source|
        report = described_class.create!(account: reporter, target_account: target, collection_ids: [second.id, first.id])
        expect(report.collection_ids).to eq([second.id, first.id])
        expect { report.change_reason!(category: :spam, rule_ids: [rule.id]) }
          .to raise_error(Mastodon::Persistence::RecordInvalid)
        expect(report.reload).to be_other
        TriggerWebhookWorker.jobs.clear

        source.transaction do
          report.change_reason!(category: :violation, rule_ids: [rule.id])
          expect(TriggerWebhookWorker.jobs).to be_empty
          raise Mastodon::Persistence::Rollback
        end

        expect(report.reload).to be_other
        expect(TriggerWebhookWorker.jobs).to be_empty

        source.transaction do
          report.change_reason!(category: :violation, rule_ids: [rule.id])
          expect(TriggerWebhookWorker.jobs).to be_empty
        end

        expect(report.reload.rule_ids).to eq([rule.id])
        expect(TriggerWebhookWorker.jobs.map { |job| job.fetch('args') }).to eq([['report.updated', 'Report', report.id]])
        report.remove_collection_evidence!([first.id])
        expect(report.collection_ids).to eq([second.id])
        report.reassign_reporter!(target)
        expect(report.reload).to have_attributes(account_id: target.id, rule_ids: [rule.id])
      end
    end
  end

  describe '#change_reason!' do
    it 'validates omitted fields against the stored reason and rolls back a mismatched pair' do
      report = Fabricate(:report)
      stale = described_class.find(report.id)
      rule = Fabricate(:rule)
      report.change_reason!(category: :violation, rule_ids: [rule.id])

      expect { stale.change_reason!(category: :spam) }
        .to raise_error(Mastodon::Persistence::RecordInvalid)
      expect(report.reload).to have_attributes(category: 'violation', rule_ids: [rule.id])

      stale.change_reason!(category: :spam, rule_ids: nil)

      expect(report.reload).to have_attributes(category: 'spam', rule_ids: nil)
    end

    it 'does not restore an old category when only rule IDs are supplied' do
      first, second = Fabricate.times(2, :rule)
      report = Fabricate(:report)
      stale = described_class.find(report.id)
      report.change_reason!(category: :violation, rule_ids: [first.id])

      stale.change_reason!(rule_ids: [second.id])

      expect(report.reload).to have_attributes(category: 'violation', rule_ids: [second.id])
    end
  end

  describe '#reassign_reporter!' do
    it 'does not steal a report that another transfer already reassigned' do
      report = Fabricate(:report)
      stale = described_class.find(report.id)
      first = Fabricate(:account)
      report.reassign_reporter!(first)

      stale.reassign_reporter!(Fabricate(:account))

      expect(stale.account_id).to eq(first.id)
      expect(report.reload.account_id).to eq(first.id)
    end
  end

  describe 'review updates from separate report snapshots' do
    it 'does not overwrite assignment or evidence from another moderation action' do
      report = Fabricate(:report, status_ids: [1])
      stale_resolution = described_class.find(report.id)
      stale_evidence = described_class.find(report.id)
      moderator = Fabricate(:account)

      report.assign_to_self!(moderator)
      report.add_status_evidence!([2, 1])
      stale_evidence.add_status_evidence!([3])
      stale_resolution.resolve!(moderator)
      stale_evidence.remove_status_evidence!([2])

      expect(report.reload).to have_attributes(assigned_account_id: moderator.id,
                                               action_taken_by_account_id: moderator.id,
                                               status_ids: [1, 3])
    end
  end

  describe '.open_evidence_ids' do
    it 'returns each evidence ID once and only from open reports about the specified account' do
      target = Fabricate(:account)
      Fabricate(:report, target_account: target, status_ids: [1, 2])
      Fabricate(:report, target_account: target, status_ids: [2, 3])
      Fabricate(:report, target_account: target, status_ids: [4], action_taken_at: 1.day.ago)
      Fabricate(:report, status_ids: [5])

      expect(described_class.open_evidence_ids(target.id)).to match_array([1, 2, 3])
      expect(described_class.open_evidence?(target_account_id: target.id, status_id: 3)).to be true
      expect(described_class.open_evidence?(target_account_id: target.id, status_id: 4)).to be false
    end
  end
end
