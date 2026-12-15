# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Accounts Notes API' do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  let(:account) { Fabricate(:account) }
  let(:comment) { 'foo' }

  describe 'POST /api/v1/accounts/:account_id/note' do
    subject do
      post "/api/v1/accounts/#{account.id}/note", params: { comment: comment }, headers: headers
    end

    context 'when account note has reasonable length', :aggregate_failures do
      let(:comment) { 'foo' }

      it 'updates account note' do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(AccountNote.find_by(account_id: user.account.id, target_account_id: account.id).comment).to eq comment
      end
    end

    context 'when account note exceeds allowed length', :aggregate_failures do
      let(:comment) { 'a' * AccountNote::COMMENT_SIZE_LIMIT * 2 }

      it 'does not create account note' do
        subject

        expect(response).to have_http_status(422)
        expect(response.content_type)
          .to start_with('application/json')
        expect(AccountNote.where(account_id: user.account.id, target_account_id: account.id)).to_not exist
      end
    end
  end

  it 'writes and clears only the caller’s private note, leaving an identical write unchanged' do
    another_author = Fabricate(:account)
    other_note = Fabricate(:account_note, account: another_author, target_account: account, comment: 'Other private note')
    url = "/api/v1/accounts/#{account.id}/note"

    post url, params: { comment: 'My private note' }, headers: headers
    expect(response.parsed_body).to include('note' => 'My private note')
    original = AccountNote.find_pair(user.account_id, account.id)

    travel 1.minute do
      post url, params: { comment: 'My private note' }, headers: headers
      expect(AccountNote.find_pair(user.account_id, account.id).updated_at).to eq(original.updated_at)

      post url, params: { comment: '  ' }, headers: headers
      expect(response.parsed_body).to include('note' => '')
    end

    expect(AccountNote.find_pair(user.account_id, account.id)).to be_nil
    expect(other_note.reload.comment).to eq('Other private note')
  end
end
