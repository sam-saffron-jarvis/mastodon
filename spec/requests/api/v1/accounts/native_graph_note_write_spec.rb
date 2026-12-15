# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Relationship account note write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  let!(:user) { Fabricate(:user) }
  let!(:target) { Fabricate(:remote_account) }
  let(:forward_key) { ['relationships', user.account_id, target.id] }
  let(:reverse_key) { ['relationships', target.id, user.account_id] }

  after do
    Account.where(id: [user.account_id, target.id]).delete_all
  end

  it 'creates, updates, and clears a private note, preserving unchanged timestamps and cache entries', :aggregate_failures do
    Rails.cache.write(reverse_key, { account_note: {} })
    write_note('Café')
    expect(response.parsed_body).to include(id: target.id.to_s, note: 'Café')
    expect(Rails.cache.read(reverse_key)).to be_nil
    note = AccountNote.find_pair(user.account_id, target.id)
    expect(note.comment).to eq('Café')

    Rails.cache.write(reverse_key, { account_note: {} })
    travel 1.minute do
      write_note('Café')
      expect(note.reload.updated_at).to eq(note.created_at)
      expect(Rails.cache.read(reverse_key)).to eq(account_note: {})

      write_note('Updated')
      expect(response.parsed_body).to include(note: 'Updated')
      expect(note.reload.updated_at).to be > note.created_at
      expect(Rails.cache.read(reverse_key)).to be_nil
    end

    write_note('  ')
    expect(response.parsed_body).to include(note: '')
    expect(AccountNote.exists_between?(user.account_id, target.id)).to be(false)
    expect(Rails.cache.read(forward_key)).to include(account_note: { target.id => nil })
  end

  it 'preserves validation and does not select a different writer for the old header', :aggregate_failures do
    oversized = 'a' * (AccountNote::COMMENT_SIZE_LIMIT + 1)
    write_note(oversized, legacy_header: false)
    expect(response).to have_http_status(422)
    stock = response.parsed_body
    write_note(oversized)
    expect(response.parsed_body).to eq(stock)
    expect(AccountNote.exists_between?(user.account_id, target.id)).to be(false)

    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil) do
      write_note('Stock')
      expect(response.parsed_body).to include(note: 'Stock')
    end
  end

  def write_note(comment, legacy_header: true)
    request_headers = legacy_header ? headers.merge('X-Qsql-Write' => '1') : headers
    post "/api/v1/accounts/#{target.id}/note", headers: request_headers, params: { comment: }, as: :json
  end
end
