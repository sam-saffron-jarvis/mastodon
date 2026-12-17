# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Home', :inline_jobs do
  let(:user)    { Fabricate(:user) }
  let(:scopes)  { 'read:statuses' }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'GET /api/v1/timelines/home' do
    subject do
      get '/api/v1/timelines/home', headers: headers, params: params
    end

    let(:params) { {} }

    it_behaves_like 'forbidden for wrong scope', 'write write:statuses'

    context 'when the timeline is available' do
      let(:home_statuses) { Status.account_feed_statuses(bob.id, limit: 4) + Status.account_feed_statuses(ana.id, limit: 2) }
      let!(:bob)          { Fabricate(:account) }
      let!(:tim)          { Fabricate(:account) }
      let!(:ana)          { Fabricate(:account) }

      before do
        user.account.follow!(bob)
        user.account.follow!(ana)
        quoted = PostStatusService.new.call(bob, text: 'New toot from bob.')
        PostStatusService.new.call(tim, text: 'New toot from tim.')
        reblogged = PostStatusService.new.call(tim, text: 'New toot from tim, which will end up boosted.')
        ReblogService.new.call(bob, reblogged)
        # TODO: use PostStatusService argument when available rather than manually creating quote
        quoting = PostStatusService.new.call(bob, text: 'Self-quote from bob.')
        Quote.new(status: quoting, quoted_status: quoted, state: :accepted).tap(&:save!)
        PostStatusService.new.call(ana, text: 'New toot from ana.')
      end

      it 'returns http success and statuses of followed users' do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')

        expect(response.parsed_body.pluck(:id)).to match_array(home_statuses.map { |status| status.id.to_s })
      end

      it 'matches the complete REST expansion for boosts, quotes and mentions' do
        PostStatusService.new.call(bob, text: "@#{ana.username} #example <&>")
        statuses = home_statuses.sort_by(&:id).reverse
        relationships = StatusRelationshipsPresenter.new(statuses, user.account_id)
        expected = statuses.map do |status|
          REST::StatusSerializer.new(status, scope: user, scope_name: :current_user, relationships:).serializable_hash
        end

        subject

        expect(response.body).to eq(ActiveSupport::JSON.encode(expected, escape: false))
        get '/api/v1/timelines/home', headers: headers.merge('X-Ar-Fixed' => '1')
        expect(response.body).to eq(ActiveSupport::JSON.encode(expected, escape: false))
      end

      context 'when fetching the nearest page with an exclusion filter' do
        let(:params) { { min_id: 0, limit: 3, exclude_quotes: 'false' } }

        it 'excludes quotes before selecting the nearest statuses and returns them newest first' do
          expected_ids = home_statuses.reject(&:quote).map(&:id).min(params[:limit]).reverse.map(&:to_s)
          queries = capture_notifications('sql.qsql') { subject }

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body.pluck(:id)).to eq(expected_ids)
          expect(queries.map { |query| query.payload[:label] }).to include('HomeStatusPageQueries::OldestWindow')
        end
      end

      context 'with limit param' do
        let(:params) { { limit: 1 } }

        it 'returns only the requested number of statuses with pagination headers', :aggregate_failures do
          subject

          expect(response.parsed_body.size).to eq(params[:limit])

          expect(response)
            .to include_pagination_headers(
              prev: api_v1_timelines_home_url(limit: params[:limit], min_id: Status.latest_for_account(ana.id).id),
              next: api_v1_timelines_home_url(limit: params[:limit], max_id: Status.latest_for_account(ana.id).id)
            )
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end

    it 'resolves feature approval, Everyone and emoji after loading the Home page', :aggregate_failures do
      everyone = UserRole.everyone
      author = Fabricate(:user, role: nil, account_attributes: { locked: true, discoverable: true }).account
      follow = user.account.follow!(author)
      emoji = Fabricate(:custom_emoji)
      status = PostStatusService.new.call(author, text: "A post with :#{emoji.shortcode}:")
      Rails.cache.delete(EntityCache.instance.to_key(:emoji, emoji.shortcode, nil))
      allow(HomeStatusPage).to receive(:preload_render_quote_accounts).and_wrap_original do |preload, statuses, **options|
        preload.call(statuses, **options)
        # These writes happen after the page and its authors have been loaded.
        follow.delete
        everyone.update!(highlighted: true)
      end
      queries = capture_notifications(/\Asql\.qsql(?:\.entity_cache)?\z/) { subject }

      expect(response).to have_http_status(:ok)
      rendered = response.parsed_body.find { |entry| entry[:id] == status.id.to_s }
      expect(rendered).to include(emojis: [include(shortcode: emoji.shortcode)])
      expect(rendered[:account]).to include(feature_approval: include(current_user: 'denied'), roles: [include(id: everyone.id.to_s)])
      expect(queries.map { |event| event.payload[:label] }).to include('HomeStatusRenderReadsQueries::Follows', 'NativeApiAuthQueries::FindEveryone', a_string_starting_with('EntityCacheQueries::Emojis'))
      expect(queries.count { |event| event.payload[:label] == 'HomeStatusRenderReadsQueries::Follows' }).to eq(1)
    end

    it 'batches the follow decisions for every rendered author into one query', :aggregate_failures do
      first = Fabricate(:account, locked: true, discoverable: true)
      second = Fabricate(:account, locked: true, discoverable: true)
      user.account.follow!(first)
      user.account.follow!(second)
      first_status = PostStatusService.new.call(first, text: 'first locked author')
      second_status = PostStatusService.new.call(second, text: 'second locked author')

      events = capture_notifications('sql.qsql') { subject }

      expect(response).to have_http_status(:ok)
      labels = events.map { |event| event.payload[:label] }
      expect(labels.count('HomeStatusRenderReadsQueries::Follows')).to eq(1)
      expect(labels).not_to include('HomeStatusPageQueries::Follows')
      rendered = response.parsed_body.index_by { |entry| entry[:id] }
      expect(rendered.dig(first_status.id.to_s, :account, :feature_approval, :current_user)).to eq('automatic')
      expect(rendered.dig(second_status.id.to_s, :account, :feature_approval, :current_user)).to eq('automatic')
    end

    context 'when the timeline is regenerating' do
      let(:async_refresh) { AsyncRefresh.create("account:#{user.account_id}:regeneration") }

      before { async_refresh }

      it 'returns http partial content' do
        subject

        expect(response).to have_http_status(206)
        expect(response.headers['Mastodon-Async-Refresh']).to eq "id=\"#{async_refresh.id}\", retry=5"
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'without an authorization header' do
      let(:headers) { {} }

      it 'returns http unauthorized' do
        subject

        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'without a user context' do
      let(:token) { Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: scopes) }

      it 'returns http unprocessable entity', :aggregate_failures do
        subject

        expect(response)
          .to have_http_status(422)
          .and not_have_http_link_header
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end
end
