# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Reports' do
  include_context 'with API authentication', oauth_scopes: 'write:reports'

  describe 'POST /api/v1/reports' do
    subject do
      post '/api/v1/reports', headers: headers, params: params
    end

    let!(:admin)         { Fabricate(:admin_user) }
    let(:target_account) { Fabricate(:account) }
    let(:category)       { 'other' }
    let(:forward)        { nil }
    let(:rule_ids)       { nil }
    let(:status_ids)     { nil }
    let(:collection_ids) { nil }

    let(:params) do
      {
        status_ids:,
        collection_ids:,
        account_id: target_account.id,
        comment: 'reasons',
        category:,
        rule_ids:,
        forward:,
      }
    end

    it_behaves_like 'forbidden for wrong scope', 'read read:reports'

    it 'creates a report', :aggregate_failures, :inline_jobs do
      emails = capture_emails { subject }

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(response.parsed_body).to match(
        a_hash_including(
          category: category,
          comment: 'reasons'
        )
      )

      expect(Report.targeting_account(target_account.id)).to_not be_empty
      expect(Report.targeting_account(target_account.id).first.comment).to eq 'reasons'
      expect(Report.targeting_account(target_account.id).first.application).to eq token.application

      expect(emails.size)
        .to eq(1)
      expect(emails.first)
        .to have_attributes(
          to: contain_exactly(admin.email),
          subject: eq(I18n.t('admin_mailer.new_report.subject', instance: Rails.configuration.x.local_domain, id: Report.targeting_account(target_account.id).first.id))
        )
    end

    it 'respects staff authorization separately from email settings', :inline_jobs do
      moderator = Fabricate(:moderator_user)
      moderator.update!(settings_attributes: { 'notification_emails.report' => false })
      outsider = Fabricate(:user)
      outsider.update!(settings_attributes: { 'notification_emails.report' => true })
      allow(LocalNotificationWorker).to receive(:perform_async).and_call_original

      emails = capture_emails { subject }

      report = Report.targeting_account(target_account.id).sole
      expect(LocalNotificationWorker).to have_received(:perform_async).with(moderator.account_id, report.id, 'Report', 'admin.report')
      expect(LocalNotificationWorker).not_to have_received(:perform_async).with(outsider.account_id, report.id, 'Report', 'admin.report')
      expect(emails.flat_map(&:to)).to eq([admin.email])
    end

    context 'when a category is chosen' do
      let(:category) { 'spam' }

      it 'saves category' do
        subject

        expect(Report.targeting_account(target_account.id).first.spam?).to be true
      end
    end

    context 'when violated rules are chosen' do
      let(:rule)     { Fabricate(:rule) }
      let(:category) { 'violation' }
      let(:rule_ids) { [rule.id] }

      it 'saves category and rule_ids' do
        subject

        expect(Report.targeting_account(target_account.id).first.violation?).to be true
        expect(Report.targeting_account(target_account.id).first.rule_ids).to contain_exactly(rule.id)
      end
    end

    context 'with attached status' do
      let(:status) { Fabricate(:status, account: target_account) }
      let(:status_ids) { [status.id] }

      it 'creates a report including the status ids', :aggregate_failures, :inline_jobs do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body).to match(
          a_hash_including(
            status_ids: [status.id.to_s],
            category: category,
            comment: 'reasons'
          )
        )
      end

      context 'when a status does not belong to the reported account' do
        let(:status) { Fabricate(:status) }

        it 'returns http not found' do
          subject

          expect(response).to have_http_status(404)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end

    context 'with attached collection' do
      let(:collection) { Fabricate(:collection, account: target_account) }
      let(:collection_ids) { [collection.id] }

      it 'creates a report including the collection ids', :aggregate_failures, :inline_jobs do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body).to match(
          a_hash_including(
            collection_ids: [collection.id.to_s],
            category: category,
            comment: 'reasons'
          )
        )
      end

      context 'when a collection does not belong to the reported account' do
        let(:collection) { Fabricate(:collection) }

        it 'returns http not found' do
          subject

          expect(response).to have_http_status(404)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end
  end
end
