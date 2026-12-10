# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Local quote create rendering', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  let(:author) { Fabricate(:user).account }
  let(:typed_tagged_statuses) { [] }
  let(:typed_format_reads) { [] }
  let(:typed_user_reads) { [] }
  let(:fail_tagged_read) { false }
  let(:render_query_cache) { false }
  let(:target) { Fabricate(:status, account: author, text: 'Original target body', visibility: :public, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16) }

  around do |example|
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1', QSQL_QUOTE_TARGET_EXPERIMENT: nil) { example.run }
  end

  before do
    target
    headers
    # Make independent writes visible where the stock reader would see them.
    # The cached control checks the opposite case: a prior read still wins.
    allow_any_instance_of(Api::V1::StatusesController).to receive(:create).and_wrap_original do |action|
      if render_query_cache
        ApplicationRecord.cache { action.call }
      else
        ApplicationRecord.uncached { action.call }
      end
    end
    allow_any_instance_of(NativeQuoteRender).to receive(:raw_association_result).and_wrap_original do |read, connection, db, query, id, **options|
      read.call(connection, db, query, id, **options).tap do |result|
        next unless result

        typed_format_reads << [query, id] if [NativeQuoteRenderQueries::Quote, NativeQuoteRenderQueries::Mentions].include?(query)
        typed_user_reads << [id, result.columns] if query.equal?(NativeQuoteRenderQueries::User)
        next unless query.equal?(NativeQuoteRenderQueries::TaggedObjects)

        typed_tagged_statuses << id
        raise PG::QueryCanceled, 'recoverable read failure after typed render SELECT' if fail_tagged_read && id == target.id
      end
    end
    allow(NativeQuoteRender).to receive(:for).and_call_original
  end

  def post_quote(typed:, **params)
    request_headers = typed ? headers.merge('X-Qsql-Write' => '1') : headers
    post '/api/v1/statuses', headers: request_headers, params: { status: 'Plain local quote', quoted_status_id: target.id.to_s, **params }, as: :json
  end

  def after_dispatch(&scene)
    allow(ActivityPub::DistributionWorker).to receive(:perform_async).and_wrap_original do |enqueue, id|
      enqueue.call(id)
      Thread.new do
        ApplicationRecord.with_connection do
          # A separate connection must see an accepted quote and its post.
          quote = Quote.find_by!(status_id: id)
          raise 'distribution ran before quote acceptance committed' unless quote.accepted?

          scene.call(quote)
        end
      end.value
    end
  end

  it 'matches the stock response bytes except for the newly allocated post ID', :aggregate_failures do
    freeze_time do
      post_quote(typed: false)
      expect(response).to have_http_status(:ok)
      stock_id = response.parsed_body.fetch(:id)
      stock = response.body.gsub(stock_id, '<new status id>')
      expect(NativeQuoteRender).not_to have_received(:for)
      Status.find(stock_id).destroy!

      post_quote(typed: true)
      expect(response).to have_http_status(:ok)
      rendered_id = response.parsed_body.fetch(:id)
      expect(response.body.gsub(rendered_id, '<new status id>')).to eq(stock)
      expect(typed_tagged_statuses).to include(target.id)
      expect(typed_user_reads).to include([author.id, User.column_names])
      expect(typed_format_reads).to include([NativeQuoteRenderQueries::Mentions, rendered_id.to_i])
      expect(typed_format_reads.select { |_, id| id == target.id }).to eq([
        [NativeQuoteRenderQueries::Quote, target.id], [NativeQuoteRenderQueries::Mentions, target.id],
      ])
    end
  end

  [false, true].each do |typed|
    context "with #{typed ? 'typed' : 'stock'} rendering" do
      it 'keeps the authorized target and counter but renders late payload and relationship facts', :aggregate_failures do
        stat = target.status_stat
        stat.update!(quotes_count: 3)
        author.update!(display_name: 'Authorized author')
        mentioned_id = Fabricate(:account).id
        target_id = target.id
        author_id = author.id
        viewer_id = user.account_id

        after_dispatch do |quote|
          Status.where(id: target_id).update_all(text: 'Not the authorized row')
          Account.where(id: author_id).update_all(display_name: 'Not the authorized author')
          StatusStat.where(status_id: target_id).update_all(quotes_count: 100)
          AccountStat.where(account_id: author_id).update_all(followers_count: 17)
          Mention.create!(status_id: target_id, account_id: mentioned_id, silent: false)
          StatusPin.create!(status_id: quote.status_id, account_id: viewer_id)
        end

        # This scene is later than dispatch and later than the first nested
        # serializer field. An eager flag map would still contain false.
        allow_any_instance_of(REST::ShallowStatusSerializer).to receive(:replies_count).and_wrap_original do |count|
          count.call.tap do
            Thread.new do
              ApplicationRecord.with_connection do
                BookmarkRepository.create_or_find!(account: Account.find(viewer_id), status: Status.find(target_id))
              end
            end.value
          end
        end

        post_quote(typed:)

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include(pinned: true, quote: a_hash_including(state: 'accepted'))
        expect(response.parsed_body.dig(:quote, :quoted_status)).to include(
          id: target_id.to_s, content: include('Original target body'), quotes_count: 4, bookmarked: true,
          account: a_hash_including(display_name: 'Authorized author', followers_count: 17),
          mentions: [a_hash_including(id: mentioned_id.to_s)]
        )
        expect(typed_tagged_statuses.count(target_id)).to eq(typed ? 1 : 0)
      end

      it 'observes a new incoming block at render time without reading the hidden payload', :aggregate_failures do
        target_id = target.id
        after_dispatch do |quote|
          Block.create!(account_id: quote.quoted_account_id, target_account_id: quote.account_id)
        end

        post_quote(typed:)

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body[:quote]).to eq('state' => 'unauthorized', 'quoted_status' => nil)
        expect(Quote.find_by!(quoted_status_id: target_id, account_id: user.account_id)).to be_accepted
        expect(typed_tagged_statuses).not_to include(target_id)
        expect(typed_format_reads.map(&:last)).not_to include(target_id)
      end
    end
  end

  context 'with an existing Rails query cache entry' do
    let(:render_query_cache) { true }

    it 'retains the cached account stat when an independent write follows its stock read', :aggregate_failures do
      author_id = author.id
      AccountStat.find_by!(account_id: author_id).update!(followers_count: 4)
      allow(ActivityPub::DistributionWorker).to receive(:perform_async).and_wrap_original do |enqueue, id|
        enqueue.call(id)
        expect(Account.find(author_id).account_stat.followers_count).to eq(4)
        Thread.new do
          AccountStat.with_connection { AccountStat.where(account_id: author_id).update_all(followers_count: 9) }
        end.value
      end

      post_quote(typed: true)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig(:quote, :quoted_status, :account, :followers_count)).to eq(4)
      expect(AccountStat.uncached { AccountStat.find_by!(account_id: author_id).followers_count }).to eq(9)
      expect(typed_tagged_statuses).to include(target.id)

      # The statement template is now warm, but the result must not carry
      # over to a new request after the old request's query cache is gone.
      allow(ActivityPub::DistributionWorker).to receive(:perform_async).and_call_original
      post_quote(typed: true)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig(:quote, :quoted_status, :account, :followers_count)).to eq(9)
    end
  end

  it 'leaves a scoped, locking tagged-object read on Rails', :aggregate_failures do
    typed_target = target.id
    allow_any_instance_of(REST::ShallowStatusSerializer).to receive(:tagged_collections).and_wrap_original do |read|
      TaggedObject.lock.scoping(all_queries: true) { read.call }
    end

    events = capture_notifications('sql.active_record') { post_quote(typed: true) }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig(:quote, :quoted_status, :tagged_collections)).to eq([])
    expect(typed_tagged_statuses).not_to include(typed_target)
    expect(events.map { |event| event.payload[:sql] }).to include(a_string_matching(/FROM "tagged_objects".*FOR UPDATE/))
  end

  it 'keeps rich create responses on the stock renderer', :aggregate_failures do
    post_quote(typed: true, spoiler_text: 'A content warning')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(spoiler_text: 'A content warning', quote: a_hash_including(state: 'accepted'))
    expect(NativeQuoteRender).not_to have_received(:for)
  end

  context 'when a typed render read fails' do
    let(:fail_tagged_read) { true }

    it 'falls back at that field without replaying the committed post', :aggregate_failures do
      post_quote(typed: true)

      expect(typed_tagged_statuses.count(target.id)).to eq(1)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig(:quote, :quoted_status, :tagged_collections)).to eq([])
      expect(user.account.statuses.sole.quote).to be_accepted
    end
  end
end
