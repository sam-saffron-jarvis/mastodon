# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/api/web/settings' do
  describe 'PATCH /api/web/settings' do
    let(:user) { Fabricate :user }

    context 'when signed in' do
      before { sign_in(user) }

      it 'updates setting and responds with success' do
        patch '/api/web/settings', params: { data: { 'onboarded' => true } }

        expect(WebSettings.fetch(user))
          .to include('onboarded' => 'true')

        expect(response)
          .to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when not signed in' do
      it 'responds with unprocessable and does not modify setting' do
        patch '/api/web/settings', params: { data: { 'onboarded' => true } }

        expect(WebSettings.fetch(user))
          .to be_nil

        expect(response)
          .to have_http_status(422)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'on the standalone writer', :clean_committed_records, use_transactional_tests: false do
      include_context 'with the standalone writer'

      it 'replaces one document without changing another user or encoding its contents twice' do
        user.id
        other = Fabricate(:user)
        original = { 'first' => [false, 0, nil, 'quoted " text'] }
        replacement = { 'second' => { 'enabled' => true } }
        with_standalone_writer do
          WebSettings.replace!(user, original)
          WebSettings.replace!(other, original)
          expect(WebSettings.fetch(user)).to eq(original)
          WebSettings.replace!(user, replacement)
          expect(WebSettings.fetch(user)).to eq(replacement)
          expect(WebSettings.fetch(other)).to eq(original)
        end
      end
    end
  end
end
