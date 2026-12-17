# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Statuses Contexts' do
  describe 'GET /api/v1/statuses/:status_id/context' do
    context 'with an oauth token' do
      let(:user) { Fabricate(:user) }
      let(:client_app) { Fabricate(:application, name: 'Test app', website: 'http://testapp.com') }
      let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: scopes) }
      let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

      let(:scopes) { 'read:statuses' }

      it 'schedules remote reply refresh only when due, without hydrating the native context root', :aggregate_failures do
        remote = Fabricate(:remote_account)
        due = Fabricate(:status, account: remote, created_at: 1.hour.ago)
        recent = Fabricate(:status, account: remote, created_at: 1.hour.ago, fetched_replies_at: 1.minute.ago)
        native_headers = headers.merge('X-Qsql-Native' => '1')
        expect(NativeStatusContext).to receive(:new).twice.and_call_original
        expect(Status).not_to receive(:instantiate)

        get "/api/v1/statuses/#{due.id}/context", headers: native_headers
        expect(response).to have_http_status(:ok)
        get "/api/v1/statuses/#{recent.id}/context", headers: native_headers
        expect(response).to have_http_status(:ok)

        expect(ActivityPub::FetchAllRepliesWorker.jobs.pluck('args').map(&:first)).to eq([due.id])
      end

      it 'renders both walks from their authorized rows without reloading posts or parents', :aggregate_failures do
        parent = Fabricate(:status, text: 'In the beginning')
        root = Fabricate(:status, thread: parent)
        reply = Fabricate(:status, thread: root, text: 'Visible snapshot')
        Fabricate(:favourite, account: user.account, status: reply)
        headers
        allow(Status).to receive(:instantiate).and_call_original
        allow(NativeStatusContextQueries::MemberStatuses).to receive(:call).and_wrap_original do |query, *args, **params|
          query.call(*args, **params).tap do |members|
            next unless members.key?(reply.id)

            StatusFixture.write_row(reply, text: 'Later private edit', visibility: :private)
          end
        end

        events = capture_notifications('sql.qsql') { get "/api/v1/statuses/#{root.id}/context", headers: headers }

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body[:ancestors].sole).to include(id: parent.id.to_s, content: include('In the beginning'))
        expect(response.parsed_body[:descendants].sole).to include(id: reply.id.to_s, content: include('Visible snapshot'), favourited: true)
        expect(response.body).not_to include('Later private edit')
        expect(events.map { |e| e.payload[:label] }).not_to include('HomeStatusPageQueries::Related')
        expect(Status).not_to have_received(:instantiate)
      end

      it 'preserves the full response across the projected and model render paths', :aggregate_failures do
        quote = Fabricate(:quote, state: :accepted)
        root = Fabricate(:status, thread: quote.status)
        reply = Fabricate(:status, thread: root, account: user.account)
        Fabricate(:media_attachment, account: user.account, status: reply)
        Fabricate(:bookmark, status: reply, account: user.account)
        path = "/api/v1/statuses/#{root.id}/context"
        get path, headers: headers, params: { format: 'json' }
        expect(response).to have_http_status(:ok)
        expected = response.parsed_body
        expect(expected[:ancestors].sole.dig(:quote, :quoted_status, :id)).to eq(quote.quoted_status_id.to_s)
        expect(expected[:descendants].sole).to include(bookmarked: true)

        get path, headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq(expected)
      end

      it 'still filters a blocked quote in the ancestor of a leaf', :aggregate_failures do
        quote = Fabricate(:quote, state: :accepted)
        leaf = Fabricate(:status, account: user.account, thread: quote.status)
        user.account.block!(quote.quoted_account)

        get "/api/v1/statuses/#{leaf.id}/context", headers: headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body[:descendants]).to be_empty
        expect(response.parsed_body[:ancestors].sole[:quote]).to include(state: 'blocked_account')
      end

      it 'hydrates a visible reply’s media owner and resolves cold emoji during rendering', :aggregate_failures do
        root = Fabricate(:status)
        emoji = Fabricate(:custom_emoji)
        reply = Fabricate(:status, thread: root, text: "A reply with :#{emoji.shortcode}:")
        owner = Fabricate(:account, suspended_at: Time.current)
        media = Fabricate(:media_attachment, status: reply, account: owner)
        Rails.cache.delete(EntityCache.instance.to_key(:emoji, emoji.shortcode, nil))
        allow(HomeStatusRenderReads).to receive(:with).and_call_original
        expect(HomeStatusPage).to receive(:project).and_wrap_original do |project, graph, **options|
          project.call(graph, **options).tap do |loaded|
            rendered = loaded.find { |status| status.id == reply.id }
            attachment = rendered.media_attachments.sole
            reads = capture_notifications('sql.qsql') do
              expect(attachment.status).to equal(rendered)
              expect(attachment.account).to have_attributes(id: owner.id, suspended?: true)
            end
            expect(reads).to be_empty
          end
        end

        get "/api/v1/statuses/#{root.id}/context", headers: headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body[:descendants].sole).to include(
          id: reply.id.to_s,
          emojis: [include(shortcode: emoji.shortcode)],
          media_attachments: [include(id: media.id.to_s, url: a_string_ending_with(media_proxy_path(media.id, :original)))]
        )
        expect(HomeStatusRenderReads).to have_received(:with).with(connection_owner: CustomEmoji)
      end

      it 'leaves the existing renderer in place for a non-default request shape', :aggregate_failures do
        root = Fabricate(:status)
        reply = Fabricate(:status, thread: root)
        allow(HomeStatusPage).to receive(:preload).and_call_original
        allow(HomeStatusRenderReads).to receive(:with).and_call_original

        get "/api/v1/statuses/#{root.id}/context", headers: headers, params: { format: 'json' }

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body[:descendants].pluck(:id)).to eq([reply.id.to_s])
        expect(HomeStatusPage).to have_received(:preload).with(anything, render_media: false)
        expect(HomeStatusRenderReads).not_to have_received(:with)
      end

      context 'with a public status' do
        let(:status) { Fabricate(:status, account: user.account) }

        before { Fabricate(:status, account: user.account, thread: status) }

        it 'returns http success' do
          get "/api/v1/statuses/#{status.id}/context", headers: headers

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq('application/json')
          expect(response.parsed_body)
            .to include(ancestors: be_an(Array).and(be_empty))
            .and include(descendants: be_an(Array).and(be_present))
        end
      end

      context 'with a public status that is a reply' do
        let(:status) { Fabricate(:status, account: user.account, thread: Fabricate(:status)) }

        before { Fabricate(:status, account: user.account, thread: status) }

        it 'walks both tree directions with typed IDs and keeps stock visibility', :aggregate_failures do
          hidden = Fabricate(:status, thread: status, visibility: :private)
          kept = Fabricate(:status, thread: hidden)
          events = capture_notifications('sql.qsql') { get "/api/v1/statuses/#{status.id}/context", headers: headers }

          expect(response).to have_http_status(:ok)
          expect(events.map { |event| event.payload[:label] }).to include('NativeStatusContextQueries::Ancestors', 'NativeStatusContextQueries::Descendants')
          expect(response.parsed_body[:ancestors].pluck(:id)).to eq([status.in_reply_to_id.to_s])
          descendants = response.parsed_body[:descendants].pluck(:id)
          expect(descendants).to include(kept.id.to_s)
          expect(descendants).not_to include(hidden.id.to_s)
        end

        it 'loads both walk queries in one pipeline', :aggregate_failures do
          batches = []
          listener = Qsql.subscribe(:pipeline) { |event| batches << event.statement_count }
          begin
            get "/api/v1/statuses/#{status.id}/context", headers: headers
          ensure
            Qsql.unsubscribe(listener)
          end

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body[:ancestors]).to be_present
          expect(response.parsed_body[:descendants]).to be_present
          expect(batches).to include(2)
        end

        it 'returns http success' do
          get "/api/v1/statuses/#{status.id}/context", headers: headers

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq('application/json')
          expect(response.parsed_body)
            .to include(ancestors: be_an(Array).and(be_present))
            .and include(descendants: be_an(Array).and(be_present))
        end
      end
    end

    context 'without an oauth token' do
      it 'omits viewer-only fields on a public reply, including its quote' do
        root = Fabricate(:status)
        quote = Fabricate(:quote, state: :accepted, status: Fabricate(:status, thread: root))
        get "/api/v1/statuses/#{root.id}/context"
        expect(response).to have_http_status(:ok)
        reply = response.parsed_body[:descendants].sole
        target = reply.dig(:quote, :quoted_status)
        expect(target[:id]).to eq(quote.quoted_status_id.to_s)
        [reply, target].each { |post| expect(post.keys & %w(filtered bookmarked favourited pinned muted reblogged)).to be_empty }
      end

      context 'with a public status' do
        let(:status) { Fabricate(:status, visibility: :public) }

        before { Fabricate(:status, thread: status) }

        it 'returns http success' do
          get "/api/v1/statuses/#{status.id}/context"

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq('application/json')
          expect(response.parsed_body)
            .to include(ancestors: be_an(Array).and(be_empty))
            .and include(descendants: be_an(Array).and(be_present))
        end
      end

      context 'with a public status that is a reply' do
        let(:status) { Fabricate(:status, visibility: :public, thread: Fabricate(:status)) }

        before { Fabricate(:status, thread: status) }

        it 'returns http success' do
          get "/api/v1/statuses/#{status.id}/context"

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq('application/json')
          expect(response.parsed_body)
            .to include(ancestors: be_an(Array).and(be_present))
            .and include(descendants: be_an(Array).and(be_present))
        end
      end
    end
  end
end
