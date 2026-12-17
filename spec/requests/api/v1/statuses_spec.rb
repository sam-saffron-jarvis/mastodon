# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/api/v1/statuses' do
  context 'with an oauth token' do
    include_context 'with API authentication'

    let(:client_app) { Fabricate(:application, name: 'Test app', website: 'http://testapp.com') }
    let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: scopes) }

    describe 'GET /api/v1/statuses?id[]=:id' do
      let(:status) { Fabricate(:status) }
      let(:other_status) { Fabricate(:status) }
      let(:scopes) { 'read:statuses' }

      it 'returns expected response' do
        get '/api/v1/statuses', headers: headers, params: { id: [status.id, other_status.id, 123_123] }

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body).to contain_exactly(
          hash_including(id: status.id.to_s),
          hash_including(id: other_status.id.to_s)
        )
      end

      it 'returns unique kept posts newest first and never reloads the selected bodies' do
        first = status
        last = other_status
        removed = Fabricate(:status)
        removed.discard!
        headers
        expect(Status).not_to receive(:instantiate)

        get '/api/v1/statuses', headers:, params: { id: [first.id, 0, last.id, first.id, removed.id, 2**64, "0#{last.id}"] }

        expect(response.parsed_body.pluck(:id)).to eq([last.id.to_s, first.id.to_s])
      end

      it 'includes owned and silently granted posts, but not hidden, muted or blocked authors' do
        own = Fabricate(:status, account: user.account, visibility: :direct)
        granted = Fabricate(:status, visibility: :direct)
        Fabricate(:mention, account: user.account, status: granted, silent: true)
        denied = Fabricate(:status, visibility: :private)
        silenced = Fabricate(:status, account: Fabricate(:account, silenced: true))
        muted = Fabricate(:status)
        user.account.mute!(muted.account)
        blocked = Fabricate(:status)
        blocked.account.block!(user.account)
        ids = [status, own, granted, denied, silenced, muted, blocked].map(&:id)

        get '/api/v1/statuses', headers:, params: { id: ids }
        expect(response.parsed_body.pluck(:id)).to match_array([status, own, granted].map { |post| post.id.to_s })
        expect(response.parsed_body.find { |item| item[:id] == granted.id.to_s }[:mentions]).to be_empty

        get '/api/v1/statuses', params: { id: ids }
        expect(response.parsed_body.pluck(:id)).to match_array([status, muted, blocked].map { |post| post.id.to_s })
      end

      it 'uses original flags on a boost but does not count a discarded viewer boost' do
        original = Fabricate(:status)
        boost = Fabricate(:status, reblog: original)
        old = Fabricate(:status, account: user.account, reblog: original)
        StatusFixture.write_row(old, deleted_at: Time.current)
        Fabricate(:bookmark, account: user.account, status: original)
        Fabricate(:favourite, account: user.account, status: original)

        get '/api/v1/statuses', headers:, params: { id: [boost.id] }

        flags = { bookmarked: true, favourited: true, reblogged: false }
        expect(response.parsed_body.sole).to include(**flags, reblog: include(**flags))
      end

      it 'does not copy a filter on the wrapper onto its original' do
        boost = Fabricate(:status, reblog: Fabricate(:status))
        filters = FilterRepository.new(user.account)
        rule = filters.create!(Filters::Category.new(phrase: 'wrapper', context: %w(home), action: :hide))
        filters.create_status_rule!(rule.id, status_id: boost.id)

        get '/api/v1/statuses', headers:, params: { id: [boost.id] }

        post = response.parsed_body.sole
        expect(post[:filtered].sole[:status_matches]).to eq([boost.id.to_s])
        expect(post[:reblog][:filtered]).to be_empty
      end

      it 'does not disclose a quoted body outside the requested author set' do
        quote = Fabricate(:quote, state: :accepted)
        quote.quoted_status.account.block!(user.account)
        get '/api/v1/statuses', headers:, params: { id: [quote.status_id] }
        expect(response.parsed_body.sole.fetch('quote')).to eq('state' => 'unauthorized', 'quoted_status' => nil)
      end

      context 'with too many IDs' do
        before { stub_const 'Api::BaseController::DEFAULT_STATUSES_LIMIT', 2 }

        it 'returns error response' do
          expect(NativeStatusContextQueries::MemberStatuses).not_to receive(:call)
          expect(StatusGraphQueries::FindStatuses).not_to receive(:call)
          get '/api/v1/statuses', headers: headers, params: { id: [123, 456, 789] }

          expect(response)
            .to have_http_status(422)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end

    describe 'GET /api/v1/statuses/:id' do
      subject do
        get "/api/v1/statuses/#{status.id}", headers: headers
      end

      let(:scopes) { 'read:statuses' }
      let(:status) { Fabricate(:status, account: user.account) }

      it_behaves_like 'forbidden for wrong scope', 'write write:statuses'

      it 'returns http success' do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
      end

      context 'when post includes filtered terms' do
        let(:status) { Fabricate(:status, text: 'this toot is about that banned word') }

        before do
          FilterRepository.new(user.account).create!(Filters::Category.new(phrase: 'filter1', context: %w(home), action: :hide, keywords_attributes: [{ keyword: 'banned' }, { keyword: 'irrelevant' }]))
        end

        it 'returns filter information', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:filtered][0]).to include({
            filter: a_hash_including({
              id: FilterRepository.new(user.account).categories.first.id.to_s,
              title: 'filter1',
              filter_action: 'hide',
            }),
            keyword_matches: ['banned'],
          })
        end
      end

      context 'when post is explicitly filtered' do
        let(:status) { Fabricate(:status, text: 'hello world') }

        before do
          filter = FilterRepository.new(user.account).create!(Filters::Category.new(phrase: 'filter1', context: %w(home), action: :hide))
          FilterRepository.new(user.account).create_status_rule!(filter.id, status_id: status.id)
        end

        it 'returns filter information', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:filtered][0]).to include({
            filter: a_hash_including({
              id: FilterRepository.new(user.account).categories.first.id.to_s,
              title: 'filter1',
              filter_action: 'hide',
            }),
            status_matches: [status.id.to_s],
          })
        end
      end

      context 'when reblog includes filtered terms' do
        let(:status) { Fabricate(:status, reblog: Fabricate(:status, text: 'this toot is about that banned word')) }

        before do
          FilterRepository.new(user.account).create!(Filters::Category.new(phrase: 'filter1', context: %w(home), action: :hide, keywords_attributes: [{ keyword: 'banned' }, { keyword: 'irrelevant' }]))
        end

        it 'returns filter information', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:reblog][:filtered][0]).to include({
            filter: a_hash_including({
              id: FilterRepository.new(user.account).categories.first.id.to_s,
              title: 'filter1',
              filter_action: 'hide',
            }),
            keyword_matches: ['banned'],
          })
        end
      end
    end

    describe 'POST /api/v1/statuses' do
      subject do
        post '/api/v1/statuses', headers: headers, params: params
      end

      let(:scopes) { 'write:statuses' }
      let(:params) { { status: 'Hello world' } }

      it_behaves_like 'forbidden for wrong scope', 'read read:statuses'

      context 'with a basic status body' do
        it 'returns rate limit headers', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq (RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s
        end
      end

      context 'without a quote policy' do
        let(:user) do
          Fabricate(:user, settings: { default_quote_policy: 'followers' })
        end

        it 'returns post with user default quote policy, as well as rate limit headers', :aggregate_failures do
          subject
          expect(user.setting_default_quote_policy).to eq 'followers'

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:quote_approval]).to include({
            automatic: ['followers'],
            manual: [],
            current_user: 'automatic',
          })
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq (RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s
        end
      end

      context 'without a quote policy and the user defaults to nobody' do
        let(:user) do
          Fabricate(:user, settings: { default_quote_policy: 'nobody' })
        end

        it 'returns post with user default quote policy, as well as rate limit headers', :aggregate_failures do
          subject
          expect(user.setting_default_quote_policy).to eq 'nobody'

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:quote_approval]).to include({
            automatic: [],
            manual: [],
            current_user: 'automatic',
          })
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq (RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s
        end
      end

      context 'with a quote policy' do
        let(:quoted_status) { Fabricate(:status, account: user.account) }
        let(:params) do
          {
            status: 'Hello world, this is a self-quote',
            quote_approval_policy: 'followers',
          }
        end

        it 'returns post with appropriate quote policy, as well as rate limit headers', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:quote_approval]).to include({
            automatic: ['followers'],
            manual: [],
            current_user: 'automatic',
          })
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq (RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s
        end
      end

      context 'with a self-quote post' do
        let!(:quoted_status) { Fabricate(:status, account: user.account) }
        let(:params) do
          {
            status: 'Hello world, this is a self-quote',
            quoted_status_id: quoted_status.id,
          }
        end

        it 'returns a quote post, as well as rate limit headers', :aggregate_failures do
          expect { subject }.to change { Status.kept_count_for_account(user.account.id) }.by(1)

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:quote]).to be_present
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq (RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s
        end
      end

      context 'with a quote to a non-mentioned user in a Private Mention' do
        let!(:quoted_status) { Fabricate(:status, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16) }
        let(:params) do
          {
            status: 'Hello, this is a quote',
            quoted_status_id: quoted_status.id,
            visibility: :direct,
          }
        end

        it 'returns an error and does not create a post', :aggregate_failures do
          expect { subject }.to_not change { Status.kept_count_for_account(user.account.id) }

          expect(response).to have_http_status(422)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end

      context 'with a quote to a mentioned user in a Private Mention' do
        let!(:quoted_status) { Fabricate(:status, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16) }
        let(:params) do
          {
            status: "Hello @#{quoted_status.account.acct}, this is a quote",
            quoted_status_id: quoted_status.id,
            visibility: :direct,
          }
        end

        it 'returns a quote post, as well as rate limit headers', :aggregate_failures do
          expect { subject }.to change { Status.kept_count_for_account(user.account.id) }.by(1)

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:quote]).to be_present
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq (RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s
        end
      end

      context 'with a quote in an unlisted message' do
        let!(:quoted_status) { Fabricate(:status, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16) }
        let(:params) do
          {
            status: 'Hello, this is a quote',
            quoted_status_id: quoted_status.id,
            visibility: 'unlisted',
          }
        end

        it 'returns a quote post, as well as rate limit headers', :aggregate_failures do
          expect { subject }.to change { Status.kept_count_for_account(user.account.id) }.by(1)

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:quote]).to be_present
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq (RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s
        end

        context 'when the quoter is blocked by the quotee' do
          before do
            quoted_status.account.block!(user.account)
          end

          it 'returns an error and does not create a post', :aggregate_failures do
            expect { subject }.to_not change { Status.kept_count_for_account(user.account.id) }

            expect(response).to have_http_status(404)
            expect(response.content_type)
              .to start_with('application/json')
          end
        end

        context 'when the quotee is blocked by the quoter' do
          before do
            user.account.block!(quoted_status.account)
          end

          it 'returns an error and does not create a post', :aggregate_failures do
            expect { subject }.to_not change { Status.kept_count_for_account(user.account.id) }

            expect(response).to have_http_status(404)
            expect(response.content_type)
              .to start_with('application/json')
          end
        end
      end

      context 'with a quote of a reblog' do
        let(:quoted_status) { Fabricate(:status, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16) }
        let(:reblog) { Fabricate(:status, reblog: quoted_status) }
        let(:params) do
          {
            status: 'Hello world, this is a self-quote',
            quoted_status_id: reblog.id,
          }
        end

        it 'returns a quote post, as well as rate limit headers', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:quote]).to be_present
          expect(response.parsed_body[:quote][:quoted_status][:id]).to eq quoted_status.id.to_s
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq (RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s
        end
      end

      context 'with a self-quote post and a CW but no text' do
        let(:quoted_status) { Fabricate(:status, account: user.account) }
        let(:params) do
          {
            spoiler_text: 'this is a CW',
            quoted_status_id: quoted_status.id,
          }
        end

        it 'returns a quote post, as well as rate limit headers', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:quote]).to be_present
          expect(response.parsed_body[:spoiler_text]).to eq 'this is a CW'
          expect(response.parsed_body[:content]).to include('RE: ')
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq (RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s
        end
      end

      context 'with a safeguard' do
        let!(:alice) { Fabricate(:account, username: 'alice') }
        let!(:bob)   { Fabricate(:account, username: 'bob') }

        let(:params) { { status: '@alice hm, @bob is really annoying lately', allowed_mentions: [alice.id] } }

        it 'returns serialized extra accounts in body', :aggregate_failures do
          subject

          expect(response).to have_http_status(422)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body[:unexpected_accounts].map { |a| a.slice(:id, :acct) }).to match [{ id: bob.id.to_s, acct: bob.acct }]
        end
      end

      context 'with missing parameters' do
        let(:params) { {} }

        it 'returns rate limit headers', :aggregate_failures do
          subject

          expect(response).to have_http_status(422)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
        end
      end

      context 'when exceeding rate limit' do
        before do
          rate_limiter = RateLimiter.new(user.account, family: :statuses)
          RateLimiter::FAMILIES[:statuses][:limit].times { rate_limiter.record! }
        end

        it 'returns rate limit headers', :aggregate_failures do
          subject

          expect(response).to have_http_status(429)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.headers['X-RateLimit-Limit']).to eq RateLimiter::FAMILIES[:statuses][:limit].to_s
          expect(response.headers['X-RateLimit-Remaining']).to eq '0'
        end
      end

      context 'when replying to a status' do
        let(:parent) { Fabricate(:status, visibility: :public) }
        let(:params) { { status: 'Reply', in_reply_to_id: parent.id } }

        it 'loads the reply target through the typed visibility query', :aggregate_failures do
          events = capture_notifications('sql.qsql') { subject }

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to include(in_reply_to_id: parent.id.to_s)
          expect(events.map { |event| event.payload[:label] }).to include('NativeStatusContextQueries::RootStatus')
        end

        it 'does not create a reply to a private status the viewer cannot see' do
          StatusFixture.write_row(parent, visibility: :private)

          expect { subject }.not_to change(Status, :count)
          expect(response).to have_http_status(:not_found)
        end

        it 'allows a follower to reply to a private parent', :aggregate_failures do
          StatusFixture.write_row(parent, visibility: :private)
          user.account.follow!(parent.account)

          subject

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to include(in_reply_to_id: parent.id.to_s)
          expect(parent.reload.replies_count).to eq(1)
        end

        it 'lets a mentioned recipient reply to a private mention without forcing distribution', :aggregate_failures do
          StatusFixture.write_row(parent, visibility: :direct)
          Fabricate(:mention, status: parent, account: user.account)

          post '/api/v1/statuses', headers: headers, params: params.merge(visibility: :direct)

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to include(in_reply_to_id: parent.id.to_s, visibility: 'direct')
          expect(parent.reload.replies_count).to eq(0)
        end

        it 'does not write or charge when the public parent author blocked the viewer', :aggregate_failures do
          parent.account.block!(user.account)

          expect { subject }.not_to change(Status, :count)

          expect(response).to have_http_status(:not_found)
          expect(response.parsed_body).to include(error: I18n.t('statuses.errors.in_reply_not_found'))
          expect(RateLimiter.new(user.account, family: :statuses).to_headers['X-RateLimit-Remaining']).to eq('300')
          expect(DistributionWorker.jobs).to be_empty
        end

        it 'does not reply to a discarded parent or leak that it existed', :aggregate_failures do
          parent.discard!

          expect { subject }.not_to change(Status, :count)

          expect(response).to have_http_status(:not_found)
          expect(response.parsed_body).to include(error: I18n.t('statuses.errors.in_reply_not_found'))
          expect(ActivityPub::DistributionWorker.jobs).to be_empty
        end
      end

      context 'with missing thread' do
        let(:params) { { status: 'Hello world', in_reply_to_id: 0 } }

        it 'returns http not found' do
          subject

          expect(response).to have_http_status(404)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end

      context 'when scheduling a status' do
        let(:params) { { status: 'Hello world', scheduled_at: 10.minutes.from_now } }
        let(:account) { user.account }

        it 'returns HTTP 200' do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
        end

        it 'creates a scheduled status' do
          expect { subject }.to change { scheduled_status_count(account) }.from(0).to(1)
        end

        context 'when the scheduling time is less than 5 minutes' do
          let(:params) { { status: 'Hello world', scheduled_at: 4.minutes.from_now } }

          it 'does not create a scheduled status', :aggregate_failures do
            subject

            expect(response).to have_http_status(422)
            expect(response.content_type)
              .to start_with('application/json')
            expect(scheduled_status_count(account)).to eq(0)
          end
        end

        context 'when antispam silently drops the scheduled status' do
          let(:params) do
            { status: 'check https://banned.example now', scheduled_at: 2.hours.from_now,
              in_reply_to_id: Fabricate(:status).id }
          end

          before { redis.sadd('antispam:spammy_texts', 'banned.example') }

          it 'SS-WR-03 returns the unsaved scheduled shape without a row', :aggregate_failures do
            subject

            expect(response).to have_http_status(200)
            expect(response.parsed_body)
              .to include('id' => '', 'scheduled_at' => match_api_datetime_format, 'media_attachments' => [])
            expect(scheduled_status_count(account)).to eq(0)
          end
        end
      end
    end

    describe 'DELETE /api/v1/statuses/:id' do
      subject do
        delete "/api/v1/statuses/#{status.id}", headers: headers
      end

      let(:scopes) { 'write:statuses' }
      let(:status) { Fabricate(:status, account: user.account) }
      let!(:media) { Fabricate(:media_attachment, status: status) }

      it_behaves_like 'forbidden for wrong scope', 'read read:statuses'

      it 'discards the status and schedules removal as a redraft', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body).to include(
          id: status.id.to_s,
          media_attachments: contain_exactly(
            a_hash_including(
              id: media.id.to_s,
              url: %r{/system/media_attachments/files/}
            )
          )
        )
        expect(Status.find_by(id: status.id)).to be_nil
        expect(RemovalWorker).to have_enqueued_sidekiq_job(status.id, { 'redraft' => true })
      end

      it 'does not discard an unowned status or enqueue removal', :aggregate_failures do
        other = Fabricate(:status)

        delete "/api/v1/statuses/#{other.id}", headers: headers

        expect(response).to have_http_status(:not_found)
        expect(other.reload).not_to be_discarded
        expect(RemovalWorker).not_to have_enqueued_sidekiq_job
      end

      it 'propagates discard to existing boosts, but schedules a single original removal', :aggregate_failures do
        boost = ReblogService.new.call(Fabricate(:account), status)
        Fabricate(:status_pin, status:, account: user.account)
        subject

        expect(response).to have_http_status(:ok)
        expect(Status.find_including_discarded!(boost.id)).to be_discarded
        expect(StatusPins.for_status(status.id)).to be_nil
        expect(RemovalWorker).to have_enqueued_sidekiq_job(status.id, { 'redraft' => true }).once
        expect(RemovalWorker).not_to have_enqueued_sidekiq_job(boost.id)

        delete "/api/v1/statuses/#{status.id}", headers: headers

        expect(response).to have_http_status(:not_found)
        expect(RemovalWorker).to have_enqueued_sidekiq_job(status.id, { 'redraft' => true }).once
      end

      it 'does not discard, unpin, or enqueue when the caller rolls back', :clean_committed_records, use_transactional_tests: false, aggregate_failures: true do
        token
        boost = ReblogService.new.call(Fabricate(:account), status)
        pin = Fabricate(:status_pin, status:, account: user.account)

        ApplicationRecord.transaction do
          subject

          expect(response).to have_http_status(:ok)
          expect(Status.find_including_discarded!(status.id)).to be_discarded
          expect(Status.find_including_discarded!(boost.id)).to be_discarded
          expect(StatusPins.for_status(status.id)).to be_nil
          expect(RemovalWorker).not_to have_enqueued_sidekiq_job
          raise ActiveRecord::Rollback
        end

        expect(Status.find(status.id)).not_to be_discarded
        expect(Status.find(boost.id)).not_to be_discarded
        expect(StatusPins.for_status(status.id)).to have_attributes(id: pin.id)
        expect(RemovalWorker).not_to have_enqueued_sidekiq_job
      end

      it 'does not enqueue or replay DELETE when its COMMIT reply is lost', :clean_committed_records, use_transactional_tests: false, aggregate_failures: true do
        token.update!(last_used_at: Time.current)
        boost = ReblogService.new.call(Fabricate(:account), status)
        Fabricate(:status_pin, status:, account: user.account)
        discard = Posting::Queries::MarkDiscarded
        expect(discard).to receive(:call).once.and_wrap_original do |write, db, **binds|
          write.call(db, **binds).tap do
            connection = ApplicationRecord.connection_pool.active_connection
            allow(connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
              commit.call
              raise ActiveRecord::ConnectionFailed, 'lost status delete COMMIT reply'
            end
          end
        end

        expect { subject }.to raise_error(ActiveRecord::ConnectionFailed, 'lost status delete COMMIT reply')
        expect(Status.find_including_discarded!(status.id)).to be_discarded
        expect(Status.find_including_discarded!(boost.id)).to be_discarded
        expect(StatusPins.for_status(status.id)).to be_nil
        expect(RemovalWorker).not_to have_enqueued_sidekiq_job
      end

      it 'does not discard a second time if another deletion wins after the owner read', :clean_committed_records, use_transactional_tests: false, aggregate_failures: true do
        token.update!(last_used_at: Time.current)
        persisted_status = status
        caller = Thread.current
        winner_finished = false
        allow(Posting::Queries::LockForDiscard).to receive(:call).and_wrap_original do |lock, db, **binds|
          if Thread.current.equal?(caller) && !winner_finished && binds[:id] == persisted_status.id
            winner_finished = true
            on_separate_database_connection(ApplicationRecord) do
              Posting::Delete.call(Status.find(persisted_status.id), redraft: false)
            end
          end
          lock.call(db, **binds)
        end

        subject

        expect(winner_finished).to be(true)
        expect(response).to have_http_status(:not_found)
        expect(RemovalWorker).to have_enqueued_sidekiq_job(persisted_status.id, { 'redraft' => false }).once
        expect(RemovalWorker).not_to have_enqueued_sidekiq_job(persisted_status.id, { 'redraft' => true })
      end

      context 'when called with truthy delete_media' do
        subject do
          delete "/api/v1/statuses/#{status.id}?delete_media=true", headers: headers
        end

        it 'discards the status and schedules removal without the redraft flag', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(Status.find_by(id: status.id)).to be_nil
          expect(RemovalWorker).to have_enqueued_sidekiq_job(status.id, { 'redraft' => false })
        end
      end
    end

    describe 'PUT /api/v1/statuses/:id' do
      subject do
        put "/api/v1/statuses/#{status.id}", headers: headers, params: params
      end

      let(:params) { { status: 'I am updated' } }
      let(:scopes) { 'write:statuses' }
      let(:status) { Fabricate(:status, account: user.account) }

      it_behaves_like 'forbidden for wrong scope', 'read read:statuses'

      it 'updates the status', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(status.reload.text).to eq 'I am updated'
      end

      it 'cannot edit another owner’s status or create its versions', :aggregate_failures do
        other = Fabricate(:status, text: 'Original')

        put "/api/v1/statuses/#{other.id}", headers: headers, params: params

        expect(response).to have_http_status(:not_found)
        expect(other.reload).to have_attributes(text: 'Original', edited_at: nil)
        expect(other.edits).to be_empty
        expect(ActivityPub::StatusUpdateDistributionWorker).not_to have_enqueued_sidekiq_job
      end

      it 'does not add versions or distribute a no-op edit', :aggregate_failures do
        status.assign_attributes(text: 'Unchanged', language: 'en', ordered_media_attachment_ids: [])
        Posting::Revision.commit!(status)

        put "/api/v1/statuses/#{status.id}", headers: headers, params: { status: 'Unchanged', language: 'en' }

        expect(response).to have_http_status(:ok)
        expect(status.reload.edits).to be_empty
        expect(ActivityPub::StatusUpdateDistributionWorker).not_to have_enqueued_sidekiq_job
      end

      context 'when updating only the quote policy' do
        let(:params) { { status: status.text, quote_approval_policy: 'public' } }

        it 'updates the status', :aggregate_failures do
          expect { subject }
            .to change { status.reload.quote_approval_policy }.to(InteractionPolicy::POLICY_FLAGS[:public] << 16)

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end

      context 'when status has non-default quote policy and param is omitted' do
        let(:status) { Fabricate(:status, account: user.account, quote_approval_policy: 'nobody') }

        it 'preserves existing quote approval policy' do
          expect { subject }
            .to_not(change { status.reload.quote_approval_policy })
        end
      end
    end
  end

  context 'without an oauth token' do
    context 'with a private status' do
      let(:status) { Fabricate(:status, visibility: :private) }

      describe 'GET /api/v1/statuses/:id' do
        it 'returns http unauthorized' do
          get "/api/v1/statuses/#{status.id}"

          expect(response).to have_http_status(404)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end

    context 'with a public status' do
      let(:status) { Fabricate(:status, visibility: :public) }

      describe 'GET /api/v1/statuses/:id' do
        it 'returns http success' do
          get "/api/v1/statuses/#{status.id}"

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end
  end
end
