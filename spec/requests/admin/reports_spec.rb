# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Reports' do
  describe 'GET /admin/reports' do
    before do
      sign_in Fabricate(:admin_user)

      Fabricate.times(2, :report)
    end

    it 'returns success' do
      get admin_reports_path

      expect(response)
        .to have_http_status(200)
    end
  end

  describe 'account moderation from a report' do
    let(:report) { Fabricate(:report) }
    let(:target) { report.target_account }
    let(:params) { { admin_account_action: { type: 'none', report_id: report.id, text: 'Staff note', send_email_notification: '0' } } }

    before { sign_in Fabricate(:admin_user) }

    it 'creates a warning for the report target and resolves the report' do
      expect { post admin_account_moderation_action_path(target.id), params: params }
        .to change { target.strikes.size }.by(1)
        .and change { report.reload.action_taken? }.from(false).to(true)

      expect(response).to redirect_to(admin_reports_path)
    end

    it 'does not use a report for a different account’s moderation action' do
      unrelated = Fabricate(:account)

      expect { post admin_account_moderation_action_path(unrelated.id), params: params }
        .not_to change { AccountWarning.count }

      expect(response).to have_http_status(404)
      expect(report.reload).not_to be_action_taken
    end

    it 'renders the form with the scoped report already loaded' do
      reads = capture_notifications('sql.qsql') { get new_admin_account_moderation_action_path(target.id, report_id: report.id, type: 'none') }

      expect(response).to have_http_status(200)
      expect(reads.count { |event| event.payload[:label] == 'ReportQueries::Find' }).to eq(1)
    end
  end

  describe 'GET /admin/reports/:id' do
    let(:report) { Fabricate(:report) }

    before do
      sign_in Fabricate(:admin_user)
    end

    shared_examples 'successful return' do
      it 'returns success' do
        get admin_report_path(report)

        expect(response)
          .to have_http_status(200)
      end
    end

    context 'with a simple report' do
      it_behaves_like 'successful return'
    end

    context 'with a reported status' do
      before do
        status = Fabricate(:status, account: report.target_account)
        report.add_status_evidence!([status.id])
      end

      it_behaves_like 'successful return'
    end

    context 'with a reported collection' do
      before do
        report.attach_collection_evidence!(Fabricate(:collection, account: report.target_account).id)
      end

      it_behaves_like 'successful return'
    end

    context 'with both status and collection' do
      before do
        status = Fabricate(:status, account: report.target_account)
        report.add_status_evidence!([status.id])
        report.attach_collection_evidence!(Fabricate(:collection, account: report.target_account).id)
      end

      it_behaves_like 'successful return'
    end
  end
end
