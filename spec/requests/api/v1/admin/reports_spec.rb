# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Reports' do
  include_context 'with API authentication', user_fabricator: :admin_user, oauth_scopes: 'admin:read:reports admin:write:reports'

  describe 'GET /api/v1/admin/reports' do
    subject do
      get '/api/v1/admin/reports', headers: headers, params: params
    end

    let(:params) { {} }

    it_behaves_like 'forbidden for wrong scope', 'write:statuses'
    it_behaves_like 'forbidden for wrong role', ''
    it_behaves_like 'forbidden for disabled user'

    context 'when there are no reports' do
      it 'returns an empty list' do
        subject

        expect(response)
          .to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body)
          .to be_empty
      end
    end

    it 'batches only the selected reports’ evidence and keeps each report’s ordering' do
      target = Fabricate(:account)
      older = Fabricate(:status, account: target, visibility: :private)
      newer = Fabricate(:status, account: target)
      newer.discard!
      retired_rule = Fabricate(:rule, deleted_at: 1.day.ago, priority: 2)
      first_rule = Fabricate(:rule, priority: 1)
      first = Fabricate(:report, target_account: target, status_ids: [older.id, newer.id, older.id], category: :violation, rule_ids: [retired_rule.id, first_rule.id])
      second = Fabricate(:report, target_account: target, status_ids: [older.id], category: :violation, rule_ids: [retired_rule.id])
      unselected = Fabricate(:status, account: target)
      Fabricate(:report, target_account: target, status_ids: [unselected.id], action_taken_at: 1.day.ago)

      reads = capture_notifications('sql.qsql') { subject }.map { |event| event.payload[:label] }

      expect(response).to have_http_status(200)
      rows = response.parsed_body.index_by { |row| row.fetch('id') }
      expect(rows.keys).to match_array([first.id.to_s, second.id.to_s])
      expect(rows.fetch(first.id.to_s).fetch('statuses').pluck('id')).to eq([newer.id.to_s, older.id.to_s])
      expect(rows.fetch(second.id.to_s).fetch('statuses').pluck('id')).to eq([older.id.to_s])
      expect(rows.fetch(first.id.to_s).fetch('rules').pluck('id')).to eq([first_rule.id.to_s, retired_rule.id.to_s])
      expect(rows.fetch(second.id.to_s).fetch('rules').pluck('id')).to eq([retired_rule.id.to_s])
      expect(reads.count('ReportQueries::EvidenceForReview')).to eq(1)
      expect(reads.count('RuleQueries::WithDiscardedByIds')).to eq(1)
      expect(reads.count('RuleTranslationQueries::ForRules')).to eq(1)
    end

    context 'when there are reports' do
      let!(:reporter) { Fabricate(:account) }
      let!(:spammer)  { Fabricate(:account) }
      let(:expected_response) do
        expected_reports.map do |report|
          hash_including({
            id: report.id.to_s,
            action_taken: report.action_taken?,
            category: report.category,
            comment: report.comment,
            account: hash_including(id: report.account.id.to_s),
            target_account: hash_including(id: report.target_account.id.to_s),
            statuses: report.statuses,
            rules: report.rules,
            forwarded: report.forwarded,
          })
        end
      end
      let!(:unrelated) { Fabricate(:report) }
      let!(:for_spammer) { Fabricate(:report, target_account: spammer) }
      let!(:from_reporter) { Fabricate(:report, account: reporter, target_account: spammer) }
      let!(:resolved_by_reporter) { Fabricate(:report, action_taken_at: 4.days.ago, account: reporter) }
      let!(:resolved_unrelated) { Fabricate(:report, action_taken_at: 20.days.ago) }
      let(:expected_reports) { [unrelated, for_spammer, from_reporter] }

      it 'returns all unresolved reports' do
        subject

        expect(response)
          .to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body)
          .to match_array(expected_response)
      end

      context 'with resolved param' do
        let(:params) { { resolved: true } }
        let(:expected_reports) { [resolved_by_reporter, resolved_unrelated] }

        it 'returns only the resolved reports' do
          subject

          expect(response.parsed_body).to match_array(expected_response)
        end
      end

      context 'with both resolved and unresolved params' do
        let(:params) { { resolved: true, unresolved: true } }
        let(:expected_reports) { [unrelated, for_spammer, from_reporter, resolved_by_reporter, resolved_unrelated] }

        it 'returns all reports' do
          subject

          expect(response.parsed_body).to match_array(expected_response)
        end
      end

      context 'with account_id param' do
        let(:params) { { account_id: reporter.id } }
        let(:expected_reports) { [from_reporter] }

        it 'returns all unresolved reports filed by the specified account' do
          subject

          expect(response.parsed_body).to match_array(expected_response)
        end
      end

      context 'with target_account_id param' do
        let(:params) { { target_account_id: spammer.id } }
        let(:expected_reports) { [for_spammer, from_reporter] }

        it 'returns all unresolved reports targeting the specified account' do
          subject

          expect(response.parsed_body).to match_array(expected_response)
        end
      end

      context 'with limit param' do
        let(:params) { { limit: 1 } }

        it 'returns only the requested number of reports' do
          subject

          expect(response.parsed_body.size).to eq(1)
        end
      end
    end
  end

  describe 'GET /api/v1/admin/reports/:id' do
    subject do
      get "/api/v1/admin/reports/#{report.id}", headers: headers
    end

    let(:report) { Fabricate(:report) }

    it_behaves_like 'forbidden for wrong scope', 'write:statuses'
    it_behaves_like 'forbidden for wrong role', ''
    it_behaves_like 'forbidden for disabled user'

    it 'returns the requested report content', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(response.parsed_body).to include(
        {
          id: report.id.to_s,
          action_taken: report.action_taken?,
          category: report.category,
          comment: report.comment,
          account: a_hash_including(id: report.account.id.to_s),
          target_account: a_hash_including(id: report.target_account.id.to_s),
          statuses: report.statuses,
          rules: report.rules,
          forwarded: report.forwarded,
        }
      )
    end
  end

  describe 'PUT /api/v1/admin/reports/:id' do
    subject do
      put "/api/v1/admin/reports/#{report.id}", headers: headers, params: params
    end

    let!(:report) { Fabricate(:report, category: :other) }
    let(:params)  { { category: 'spam' } }

    it 'updates the report category', :aggregate_failures do
      expect { subject }
        .to change { report.reload.category }.from('other').to('spam')
        .and create_an_action_log

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')

      report.reload

      expect(response.parsed_body).to include(
        {
          id: report.id.to_s,
          action_taken: report.action_taken?,
          category: report.category,
          comment: report.comment,
          account: a_hash_including(id: report.account.id.to_s),
          target_account: a_hash_including(id: report.target_account.id.to_s),
          statuses: report.statuses,
          rules: report.rules,
          forwarded: report.forwarded,
        }
      )
    end
  end

  describe 'POST #resolve' do
    subject do
      post "/api/v1/admin/reports/#{report.id}/resolve", headers: headers
    end

    let(:report) { Fabricate(:report, action_taken_at: nil) }

    it_behaves_like 'forbidden for wrong scope', 'write:statuses'
    it_behaves_like 'forbidden for wrong role', ''
    it_behaves_like 'forbidden for disabled user'

    it 'marks report as resolved', :aggregate_failures do
      expect { subject }
        .to change { report.reload.unresolved? }.from(true).to(false)
        .and create_an_action_log
      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
    end
  end

  describe 'POST #reopen' do
    subject do
      post "/api/v1/admin/reports/#{report.id}/reopen", headers: headers
    end

    let(:report) { Fabricate(:report, action_taken_at: 10.days.ago) }

    it_behaves_like 'forbidden for wrong scope', 'write:statuses'
    it_behaves_like 'forbidden for wrong role', ''
    it_behaves_like 'forbidden for disabled user'

    it 'marks report as unresolved', :aggregate_failures do
      expect { subject }
        .to change { report.reload.unresolved? }.from(false).to(true)
        .and create_an_action_log
      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
    end
  end

  describe 'POST #assign_to_self' do
    subject do
      post "/api/v1/admin/reports/#{report.id}/assign_to_self", headers: headers
    end

    let(:report) { Fabricate(:report) }

    it_behaves_like 'forbidden for wrong scope', 'write:statuses'
    it_behaves_like 'forbidden for wrong role', ''
    it_behaves_like 'forbidden for disabled user'

    it 'assigns report to the requesting user', :aggregate_failures do
      expect { subject }
        .to change { report.reload.assigned_account_id }.from(nil).to(user.account.id)
        .and create_an_action_log
      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
    end
  end

  describe 'POST #unassign' do
    subject do
      post "/api/v1/admin/reports/#{report.id}/unassign", headers: headers
    end

    let(:report) { Fabricate(:report, assigned_account_id: user.account.id) }

    it_behaves_like 'forbidden for wrong scope', 'write:statuses'
    it_behaves_like 'forbidden for wrong role', ''
    it_behaves_like 'forbidden for disabled user'

    it 'unassigns report from assignee', :aggregate_failures do
      expect { subject }
        .to change { report.reload.assigned_account_id }.from(user.account.id).to(nil)
        .and create_an_action_log
      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
    end
  end

  private

  def create_an_action_log
    change(Admin::ActionLog, :count).by(1)
  end

  describe 'report queue cursors' do
    it 'takes the closest older-to-newer window for min_id, returning it newest first' do
      target = Fabricate(:account)
      lower, first, second = Fabricate.times(3, :report, target_account: target)
      Fabricate(:report, target_account: target, action_taken_at: 1.day.ago)
      upper = Fabricate(:report, target_account: target)
      Fabricate(:report, target_account: target)

      get '/api/v1/admin/reports', headers:, params: { target_account_id: target.id, min_id: lower.id, since_id: upper.id, max_id: upper.id, limit: 2 }

      expect(response).to have_http_status(200)
      expect(response.parsed_body.pluck(:id)).to eq [second.id.to_s, first.id.to_s]
    end
  end
end
