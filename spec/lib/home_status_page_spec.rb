# frozen_string_literal: true

require 'rails_helper'

RSpec.describe HomeStatusPage do
  subject(:selection) do
    described_class.select_candidates(redis:, account_id: account.id, limit: 0,
                                      max_id:, since_id:, min_id:, filters:)
  end

  let(:account) { Fabricate(:account) }
  let(:key) { FeedManager.instance.key(:home, account.id) }
  let(:filters) { { exclude_direct: 'false' } }
  let(:max_id) { nil }
  let(:since_id) { nil }
  let(:min_id) { nil }

  before { redis.zadd(key, [[1, '00042'], [2, '43']]) }

  it 'executes the bounded kept-status query for nonempty filtered zero cap' do
    expect_load('HomeStatusPageQueries::Newest')
  end

  context 'when the reverse window has no IDs' do
    let(:since_id) { 2 }

    it 'does not ask for a database read' do
      expect(selection).not_to be_read_required
      expect(selection.load(nil)).to eq []
    end
  end

  context 'when Redis applies the unfiltered limit' do
    let(:filters) { {} }

    it 'does not ask for a database read' do
      expect(selection).not_to be_read_required
      expect(selection.load(nil)).to eq []
    end
  end

  context 'when the filtered forward window has no IDs' do
    let(:min_id) { 2 }

    it 'still executes the genuine outer kept-status query' do
      expect_load('HomeStatusPageQueries::OldestWindow')
    end
  end

  context 'when Redis members do not fit in a signed bigint' do
    let(:since_id) { 2 }

    it 'skips a single unbindable ID just like an impossible equality' do
      redis.zadd(key, 3, '0009223372036854775810')
      expect(selection).not_to be_read_required
      expect(selection.load(nil)).to eq []
    end

    it 'executes the real kept-status membership query even when every member is unbindable' do
      redis.zadd(key, [[3, '0009223372036854775810'], [4, '9223372036854775811']])
      expect_load('HomeStatusPageQueries::Newest')
    end
  end

  describe '.preload' do
    let(:original) { Fabricate(:status) }
    let(:boost) { Fabricate(:status, reblog: original) }

    it 'loads reblog counters in the same batch and defaults missing stats to zero', :aggregate_failures do
      StatusStat.upsert({ status_id: original.id, replies_count: -1, favourites_count: 7 }, unique_by: :status_id)
      StatusStat.where(status_id: boost.id).delete_all
      page = [Status.find(boost.id)]
      queries = capture_notifications('sql.qsql') { described_class.preload(page) }

      expect(queries.map { |event| event.payload[:label] }).to contain_exactly('HomeStatusPageQueries::Related', 'HomeStatusPageQueries::Payloads', 'HomeStatusPageQueries::Authors')
      expect(page.sole).to have_attributes(replies_count: 0, favourites_count: 0)
      expect(page.sole.reblog).to have_attributes(replies_count: 0, favourites_count: 7)
    end

    it 'preserves attachment order and metadata and poll arrays', :aggregate_failures do
      media = Fabricate(:media_attachment, status: original)
      first = Fabricate(:media_attachment, status: original)
      meta = { 'original' => { 'width' => 5, 'height' => 1 } }
      media.update_column(:file_meta, meta)
      original.update_columns(ordered_media_attachment_ids: [media.id, first.id, media.id])
      poll = Fabricate(:poll, status: original, account: original.account, options: ['Red, blue', 'Green'], cached_tallies: [3, 9])
      original.update_column(:poll_id, poll.id)

      status = described_class.preload([Status.find(original.id)]).sole

      expect(status.ordered_media_attachments.map(&:id)).to eq([media.id, first.id, media.id])
      expect(status.ordered_media_attachments.first.file.meta.to_json).to eq(meta.to_json)
      expect(status.preloadable_poll).to have_attributes(options: ['Red, blue', 'Green'], cached_tallies: [3, 9])
    end

    it 'hydrates an author and explicit role with the counters and application settings', :aggregate_failures do
      role = Fabricate(:user_role, highlighted: true)
      user = Fabricate(:user, role: role)
      user.update!(settings_attributes: { 'show_application' => false })
      status = Fabricate(:status, account: user.account)
      user.account.update_count!(:followers_count, 4)

      author = described_class.preload([Status.find(status.id)]).sole.account

      expect(author.followers_count).to eq(4)
      expect(author.user_shows_application?).to be false
      expect(author.user.role).to eq(role)
    end

    it 'loads active mention authors and preserves the quote inverse', :aggregate_failures do
      mentioned = Fabricate(:account)
      Fabricate(:mention, status: original, account: mentioned)
      Fabricate(:mention, status: original, silent: true)
      quote = Fabricate(:quote, status: original)

      status = described_class.preload([Status.find(original.id)]).sole

      expect(status.active_mentions.map(&:account)).to eq([mentioned])
      expect(status.quote).to eq(quote)
      expect(status.quote.status).to equal(status)
    end

    it 'retains the preview card source URL, author, and status tags', :aggregate_failures do
      tag = Fabricate(:tag, name: 'example')
      author = Fabricate(:account)
      card = Fabricate(:preview_card, author_account: author)
      original.tags << tag
      PreviewCardsStatus.create!(status: original, preview_card: card, url: 'https://example.test/original')

      status = described_class.preload([Status.find(original.id)]).sole

      expect(status.tags).to eq([tag])
      expect(status.preview_card).to eq(card)
      expect(status.preview_card).to have_attributes(author_account: author, original_url: 'https://example.test/original')
    end

    it 'preloads tagged collections and keeps unresolved tags unresolved', :aggregate_failures do
      collection = Fabricate(:collection)
      original.tagged_objects.create!(ap_type: 'FeaturedCollection', object: collection)
      original.tagged_objects.create!(ap_type: 'FeaturedCollection', object_type: 'Collection', object_id: 0)

      status = described_class.preload([Status.find(original.id)]).sole
      queries = capture_notifications('sql.active_record') do
        expect(status.tagged_objects.map(&:object)).to contain_exactly(collection, nil)
      end
      expect(queries).to be_empty
    end

    it 'loads kept quote targets in one query and leaves discarded targets absent', :aggregate_failures do
      kept = Fabricate(:status)
      discarded = Fabricate(:status)
      quoting = Fabricate(:status)
      Fabricate(:quote, status: original, quoted_status: kept)
      Fabricate(:quote, status: quoting, quoted_status: discarded)
      discarded.discard!
      statuses = described_class.preload([Status.find(original.id), Status.find(quoting.id)])

      queries = capture_notifications('sql.qsql') { described_class.preload_quote_targets(statuses) }

      expect(queries.map { |event| event.payload[:label] }).to eq(['HomeStatusPageQueries::Related'])
      expect(statuses.map { |status| status.quote.quoted_status }).to eq([kept, nil])
    end

    it 'preloads visible quote payloads without replacing reader-loaded media', :aggregate_failures do
      target = Fabricate(:status)
      nested = Fabricate(:status)
      media = Fabricate(:media_attachment, status: target, description: 'original caption')
      mention = Fabricate(:mention, status: target)
      Fabricate(:quote, status: original, quoted_status: target, state: :accepted)
      Fabricate(:quote, status: target, quoted_status: nested, state: :accepted)
      page = described_class.preload([Status.find(original.id)])
      described_class.preload_quote_targets(page)
      quoted = page.sole.quote.quoted_status
      described_class.preload_filter_inputs([quoted])
      media.update_column(:description, 'updated caption')

      described_class.preload_render_quote_accounts(page)
      described_class.preload_render_quote_status(quoted)

      queries = capture_notifications('sql.active_record') do
        expect(quoted.account).to eq(target.account)
        expect(quoted.active_mentions.map(&:account_id)).to eq([mention.account_id])
        expect(quoted.media_attachments.sole.description).to eq('original caption')
        expect(quoted.quote.quoted_status.account_id).to eq(nested.account_id)
        expect(quoted.quote.quoted_status.account).to eq(nested.account)
      end
      expect(queries).to be_empty
    end

    it 'loads only missing quoted filter inputs and uses the stock attachment order', :aggregate_failures do
      media = Fabricate(:media_attachment, status: original, description: 'caption')
      original.update_column(:ordered_media_attachment_ids, [media.id])
      status = Status.find(original.id)
      described_class.preload_filter_inputs([status])

      expect(status.association(:preloadable_poll)).to be_loaded
      expect(status.association(:media_attachments)).to be_loaded
      expect(status.ordered_media_attachments).to eq([media])
      expect(status.searchable_text).to include('caption')
    end
  end

  def expect_load(expected_query)
    calls = []
    listener = Qsql.subscribe { |event| calls << [event.label.to_s, event.rows] }
    expect(selection).to be_read_required
    expect(Qsql.with { |db| selection.load(db) }).to eq []
    expect(calls).to eq [[expected_query, 0]]
  ensure
    Qsql.unsubscribe(listener) if listener
  end
end
