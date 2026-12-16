# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Local quote create rendering', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:statuses write:statuses'

  let(:author) { Fabricate(:user).account }
  let(:target) { Fabricate(:status, account: author, text: 'Original target body', visibility: :public, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16) }

  before do
    target
    headers
    allow(StatusGraphQueries::TaggedObjectsForStatus).to receive(:call).and_call_original
    allow(StatusGraphQueries::ActiveMentionsForStatus).to receive(:call).and_call_original
    allow(Quotes::Queries::QuoteForStatus).to receive(:call).and_call_original
  end

  def post_quote(**params)
    post '/api/v1/statuses', headers: headers, params: { status: 'Plain local quote', quoted_status_id: target.id.to_s, **params }, as: :json
  end

  def after_dispatch(&scene)
    allow(ActivityPub::DistributionWorker).to receive(:perform_async).and_wrap_original do |enqueue, id|
      enqueue.call(id)
      on_separate_database_connection(Status) do
        quote = Quote.find_by!(status_id: id)
        expect(quote).to be_accepted
        scene.call(quote)
      end
    end
  end

  it 'matches the normal status response bytes and uses the status readers for the nested payload', :aggregate_failures do
    freeze_time do
      post_quote
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig(:quote, :quoted_status, :id)).to eq(target.id.to_s)
      rendered_id = response.parsed_body.fetch(:id)
      post_body = response.body
      expect(Quotes::Queries::QuoteForStatus).to have_received(:call).with(anything, status_id: target.id).once
      expect(StatusGraphQueries::ActiveMentionsForStatus).to have_received(:call).with(anything, status_id: target.id).once
      expect(StatusGraphQueries::TaggedObjectsForStatus).to have_received(:call).with(anything, status_id: target.id).once

      get "/api/v1/statuses/#{rendered_id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(post_body)
    end
  end

  [nil, 'A content warning'].each do |warning|
    context "#{warning ? 'with' : 'without'} a content warning" do
      let(:quote_params) { warning ? { spoiler_text: warning } : {} }

      it 'keeps the authorized target and counter but renders late payload and relationship facts', :aggregate_failures do
        stat = target.status_stat
        StatusFixture.counts(stat, quotes_count: 3)
        author.update!(display_name: 'Authorized author')
        mentioned_id = Fabricate(:account).id
        target_id = target.id
        author_id = author.id
        viewer_id = user.account_id

        after_dispatch do |quote|
          concurrent = Status.find(target_id)
          concurrent.text = 'Not the authorized row'
          concurrent.save!
          Account.find(author_id).update!(display_name: 'Not the authorized author')
          StatusFixture.counts(Status.find(target_id).status_stat, quotes_count: 100)
          Account.find(author_id).account_stat.update!(followers_count: 17)
          Mention.new(status_id: target_id, account_id: mentioned_id, silent: false).save!
          StatusPins.pin!(account: Account.find(viewer_id), status_id: quote.status_id)
        end

        # This write comes after the first nested serializer field. A flag
        # read buffered earlier would still report false.
        allow_any_instance_of(REST::ShallowStatusSerializer).to receive(:reblogs_count).and_wrap_original do |count|
          count.call.tap do
            on_separate_database_connection(Status) do
              BookmarkRepository.create_or_find!(account: Account.find(viewer_id), status: Status.find(target_id))
            end
          end
        end

        post_quote(**quote_params)

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include(pinned: true, spoiler_text: warning.to_s, quote: a_hash_including(state: 'accepted'))
        expect(response.parsed_body.dig(:quote, :quoted_status)).to include(
          id: target_id.to_s, content: include('Original target body'), quotes_count: 4, bookmarked: true,
          account: a_hash_including(display_name: 'Authorized author', followers_count: 17),
          mentions: [a_hash_including(id: mentioned_id.to_s)]
        )
        expect(StatusGraphQueries::TaggedObjectsForStatus).to have_received(:call).with(anything, status_id: target_id).once
      end

      it 'observes a new incoming block at render time without reading the hidden payload', :aggregate_failures do
        target_id = target.id
        after_dispatch do |quote|
          Block.create!(account_id: quote.quoted_account_id, target_account_id: quote.account_id)
        end

        post_quote(**quote_params)

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body[:quote]).to eq('state' => 'unauthorized', 'quoted_status' => nil)
        expect(Status.account_feed_statuses(user.account.id, limit: 2).sole.quote).to be_accepted
        expect(StatusGraphQueries::TaggedObjectsForStatus).not_to have_received(:call).with(anything, status_id: target_id)
        expect(StatusGraphQueries::ActiveMentionsForStatus).not_to have_received(:call).with(anything, status_id: target_id)
      end
    end
  end

  it 'keeps a loaded author stat on the authorized snapshot without sharing it between requests', :aggregate_failures do
    author.account_stat.update!(followers_count: 4)
    authorized_target = nil
    allow(Status).to receive(:find).and_wrap_original do |find, id|
      find.call(id).tap { |status| authorized_target ||= status if status.id == target.id }
    end
    allow(ActivityPub::DistributionWorker).to receive(:perform_async).and_wrap_original do |enqueue, id|
      enqueue.call(id)
      expect(authorized_target.account.account_stat.followers_count).to eq(4)
      on_separate_database_connection(Account) { Account.find(author.id).account_stat.update!(followers_count: 9) }
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig(:quote, :quoted_status, :account, :followers_count)).to eq(4)
    expect(Account.find(author.id).account_stat.followers_count).to eq(9)

    allow(ActivityPub::DistributionWorker).to receive(:perform_async).and_call_original
    post_quote

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig(:quote, :quoted_status, :account, :followers_count)).to eq(9)
  end

  it 'reads tagged collections for the selected target at its own render field', :aggregate_failures do
    collection = Fabricate(:collection, account: author)
    other_status = Fabricate(:status, account: author)
    other_collection = Fabricate(:collection, account: author)
    TaggedObject.create!(status: other_status, object: other_collection, ap_type: 'FeaturedCollection')
    allow_any_instance_of(REST::ShallowStatusSerializer).to receive(:tagged_collections).and_wrap_original do |read|
      on_separate_database_connection(TaggedObject) { TaggedObject.create!(status_id: target.id, object: collection, ap_type: 'FeaturedCollection') }
      read.call
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig(:quote, :quoted_status, :tagged_collections)).to contain_exactly(a_hash_including(id: collection.id.to_s))
    expect(StatusGraphQueries::TaggedObjectsForStatus).to have_received(:call).with(anything, status_id: target.id).once
  end

  it 'does not replay a committed post after a failed read of the nested payload', :aggregate_failures do
    allow(StatusGraphQueries::TaggedObjectsForStatus).to receive(:call).with(anything, status_id: target.id).and_wrap_original do |read, db, **binds|
      read.call(db, **binds)
      raise PG::QueryCanceled, 'render SELECT failed after the quote committed'
    end

    expect { post_quote }.to raise_error(Mastodon::Persistence::QueryCanceled, /render SELECT failed/)

    status = Status.account_feed_statuses(user.account.id, limit: 2).sole
    expect(status.quote).to be_accepted
    expect(ActivityPub::DistributionWorker.jobs.count { |job| job['args'] == [status.id] }).to eq(1)

    allow(StatusGraphQueries::TaggedObjectsForStatus).to receive(:call).and_call_original
    get "/api/v1/statuses/#{status.id}", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig(:quote, :quoted_status, :tagged_collections)).to eq([])
    expect(Status.account_feed_statuses(user.account.id, limit: 2).sole.id).to eq(status.id)
  end
end
