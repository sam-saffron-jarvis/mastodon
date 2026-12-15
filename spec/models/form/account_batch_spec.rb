# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Form::AccountBatch do
  let(:account_batch) { described_class.new }

  describe '#save' do
    subject           { account_batch.save }

    let(:account)     { Fabricate(:admin_user).account }
    let(:account_ids) { [] }
    let(:query)       { nil }
    let(:select_all_matching) { false }

    before do
      account_batch.assign_attributes(
        action: action,
        current_account: account,
        account_ids: account_ids,
        query: query,
        select_all_matching: select_all_matching
      )
    end

    context 'when restoring follow recommendations' do
      let(:action) { 'unsuppress_follow_recommendation' }
      let!(:selected) { FollowRecommendationSuppression.create!(account: Fabricate(:account)) }
      let!(:unrelated) { FollowRecommendationSuppression.create!(account: Fabricate(:account)) }

      it 'leaves all suppressions intact for an empty selection' do
        subject
        expect(selected.reload).to be_persisted
        expect(unrelated.reload).to be_persisted
      end

      it 'removes only the selected accounts, including string form values' do
        account_batch.account_ids = [selected.account_id.to_s, '']
        expect { subject }.to change { FollowRecommendationSuppression.for_account(selected.account_id) }.from(selected).to(nil)
        expect(unrelated.reload).to be_persisted
      end
    end

    context 'when action is "suspend"' do
      let(:action) { 'suspend' }

      let(:target_account)  { Fabricate(:account, username: 'batch_one') }
      let(:target_account2) { Fabricate(:account, username: 'batch_two') }

      before do
        Fabricate(:report, target_account: target_account)
        Fabricate(:report, target_account: target_account2)
      end

      context 'when accounts are passed as account_ids' do
        let(:select_all_matching) { '0' }
        let(:account_ids)         { [target_account.id, target_account2.id] }

        it 'suspends the expected users and closes open reports' do
          expect { subject }
            .to change_account_suspensions
            .and change_open_reports_for_accounts
        end
      end

      context 'when accounts are passed as a query' do
        let(:select_all_matching) { '1' }
        let(:query)               { AccountFilter.new(username: 'batch_') }

        it 'suspends the expected users and closes open reports' do
          expect { subject }
            .to change_account_suspensions
            .and change_open_reports_for_accounts
        end
      end

      private

      def change_account_suspensions
        change { relevant_account_suspension_statuses }
          .from([false, false])
          .to([true, true])
      end

      def change_open_reports_for_accounts
        change { relevant_account_unresolved_report_count }
          .from(2)
          .to(0)
      end

      def relevant_account_unresolved_report_count
        [target_account, target_account2].sum { |account| Report.open_for_target(account.id).size }
      end

      def relevant_account_suspension_statuses
        [target_account.reload, target_account2.reload].map(&:suspended?)
      end
    end

    context 'when action is "approve"' do
      let(:action) { 'approve' }
      let(:account_ids) { [unapproved_user_account.id] }
      let(:unapproved_user_account) { Fabricate :account }

      before { unapproved_user_account.user.update!(approved: false) }

      it 'approves the user of the supplied accounts' do
        expect { subject }
          .to change { unapproved_user_account.reload.user.approved? }.to(true)
      end
    end

    context 'when action is "reject"' do
      let(:action) { 'reject' }
      let(:account_ids) { [reject_user_account.id] }
      let(:reject_user_account) { Fabricate :account }

      before { reject_user_account.user.update!(approved: false) }

      it 'rejects the user of the supplied accounts' do
        expect { subject }
          .to change { reject_user_account.reload.suspended? }.to(true)
      end
    end

    context 'when action is "unknown"' do
      let(:action) { 'unknown' }
      let(:account_ids) { [account.id] }
      let(:account) { Fabricate :account }

      it 'does not change the supplied accounts' do
        expect { subject }
          .to_not(change { account.reload.updated_at })
      end
    end
  end
end
