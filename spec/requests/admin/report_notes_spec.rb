# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Report Notes' do
  describe 'POST /admin/report_notes' do
    let(:moderator) { Fabricate(:admin_user) }

    before { sign_in moderator }

    it 'returns not found before saving or rendering review for an absent report' do
      expect { post admin_report_notes_path, params: { report_note: { report_id: -1, content: '' } } }
        .not_to change(ReportNote, :count)

      expect(response).to have_http_status(404)
    end

    it 'does not resolve or log when the note fails validation' do
      report = Fabricate(:report)

      expect { post admin_report_notes_path, params: { report_note: { report_id: report.id, content: '' }, create_and_resolve: '1' } }
        .not_to change(Admin::ActionLog, :count)

      expect(response).to have_http_status(200)
      expect(report.reload).to be_unresolved
      expect(ReportNote.for_report(report.id)).to be_empty
    end

    it 'keeps the note, resolution and audit entry linked to the same report' do
      report = Fabricate(:report)

      post admin_report_notes_path, params: { report_note: { report_id: report.id, content: 'Reviewed' }, create_and_resolve: '1' }

      expect(response).to redirect_to(admin_reports_path)
      expect(report.reload.action_taken_by_account_id).to eq(moderator.account_id)
      expect(ReportNote.for_report(report.id).sole).to have_attributes(account_id: moderator.account_id, content: 'Reviewed')
      expect(Admin::ActionLog.find_by(target_type: 'Report', target_id: report.id)).to have_attributes(action: :resolve, account_id: moderator.account_id)
    end

    it 'gracefully handles invalid nested params' do
      post admin_report_notes_path(report_note: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end
end
