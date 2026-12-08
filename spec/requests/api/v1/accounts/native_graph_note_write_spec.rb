# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native graph account note write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  let!(:user) { Fabricate(:user) }
  let!(:target) { Fabricate(:remote_account) }
  let(:notes) { user.account.account_notes.where(target_account: target) }
  let(:forward_key) { ['relationships', user.account_id, target.id] }
  let(:reverse_key) { ['relationships', target.id, user.account_id] }

  around do |example|
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') { example.run }
  end

  after do
    Account.where(id: [user.account_id, target.id]).delete_all
  end

  it 'creates, updates, and clears a private note, preserving unchanged timestamps and cache entries', :aggregate_failures do
    Rails.cache.write(reverse_key, { account_note: {} })
    expect(write_note('Café')).to include(path: :native)
    expect(response.parsed_body).to include(id: target.id.to_s, note: 'Café')
    expect(Rails.cache.read(reverse_key)).to be_nil
    note = notes.sole
    expect(note.comment).to eq('Café')

    Rails.cache.write(reverse_key, { account_note: {} })
    travel 1.minute do
      expect(write_note('Café')).to include(path: :native)
      expect(note.reload.updated_at).to eq(note.created_at)
      expect(Rails.cache.read(reverse_key)).to eq(account_note: {})

      expect(write_note('Updated')).to include(path: :native)
      expect(response.parsed_body).to include(note: 'Updated')
      expect(note.reload.updated_at).to be > note.created_at
      expect(Rails.cache.read(reverse_key)).to be_nil
    end

    expect(write_note('  ')).to include(path: :native)
    expect(response.parsed_body).to include(note: '')
    expect(notes).not_to exist
    expect(Rails.cache.read(forward_key)).to include(account_note: { target.id => nil })
  end

  it 'leaves validation errors and one-opt-in requests on stock', :aggregate_failures do
    oversized = 'a' * (AccountNote::COMMENT_SIZE_LIMIT + 1)
    expect(write_note(oversized, opt_in: false)).to be_nil
    expect(response).to have_http_status(:unprocessable_content)
    stock = response.parsed_body
    expect(write_note(oversized)).to include(path: :stock)
    expect(response.parsed_body).to eq(stock)
    expect(notes).not_to exist

    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil) do
      expect(write_note('Stock')).to be_nil
      expect(response.parsed_body).to include(note: 'Stock')
    end
  end

  def write_note(comment, opt_in: true)
    request_headers = opt_in ? headers.merge('X-Qsql-Write' => '1') : headers
    events = capture_notifications('native.write_spike') do
      post "/api/v1/accounts/#{target.id}/note", headers: request_headers, params: { comment: }, as: :json
    end
    events.sole.payload unless events.empty?
  end
end
