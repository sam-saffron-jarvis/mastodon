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

  describe '.project' do
    it 'loads page authors and quote targets in one pipeline and does not refetch targets', :aggregate_failures do
      target = Fabricate(:status)
      quoting = Fabricate(:status)
      Fabricate(:quote, status: quoting, quoted_status: target, state: :accepted)
      rows = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        HomeStatusPageQueries::Related.call(db, ids: [quoting.id])
      end.values
      batches = []
      listener = Qsql.subscribe(:pipeline) { |event| batches << event.statement_count }
      page = begin
        described_class.project(rows)
      ensure
        Qsql.unsubscribe(listener)
      end

      expect(page.sole.quote.quoted_status.id).to eq(target.id)
      expect(batches).to eq([2])
      labels = capture_notifications('sql.qsql') { described_class.preload_quote_targets(page) }
      expect(labels).to be_empty
    end
  end

  describe '.preload' do
    let(:original) { Fabricate(:status) }
    let(:boost) { Fabricate(:status, reblog: original) }

    it 'loads reblog counters in the same batch and defaults missing stats to zero', :aggregate_failures do
      boost
      StatusFixture.raw_counts(StatusStat.for_status(original.id), replies_count: -1, favourites_count: 7)
      StatusFixture.remove_counts(StatusStat.for_status(boost.id))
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
      StatusFixture.write_row(original, ordered_media_attachment_ids: [media.id, first.id, media.id])
      poll = Fabricate(:poll, status: original, account: original.account, options: ['Red, blue', 'Green'], cached_tallies: [3, 9])
      StatusFixture.write_row(original, poll_id: poll.id)

      status = described_class.preload([Status.find(original.id)]).sole

      expect(status.ordered_media_attachments.map(&:id)).to eq([media.id, first.id, media.id])
      expect(status.ordered_media_attachments.first.file.meta.to_json).to eq(meta.to_json)
      attachment = status.ordered_media_attachments.first
      expect(attachment).not_to be_account_loaded
      reads = capture_notifications('sql.qsql') { expect(attachment.status).to eq(original) }
      expect(reads.map { |event| event.payload[:label] }).to include('StatusGraphQueries::FindStatus')
      expect(status.preloadable_poll).to have_attributes(options: ['Red, blue', 'Green'], cached_tallies: [3, 9])
    end

    it 'hydrates media status and actual owner in the payload and author batches', :aggregate_failures do
      other = Fabricate(:status)
      suspended = Fabricate(:account, suspended_at: Time.current)
      local = Fabricate(:media_attachment, status: original, account: original.account)
      held = Fabricate(:media_attachment, status: other, account: suspended)
      page = [Status.find(original.id), Status.find(other.id)]
      urls = media_urls(MediaAttachment.find(local.id))
      expect(urls).not_to eq(media_proxy_urls(local))

      queries = capture_notifications('sql.qsql') do
        ar_queries = capture_notifications('sql.active_record') do
          described_class.preload(page, render_media: true)
          local_media, held_media = page.map { |status| status.media_attachments.sole }
          expect(local_media.status).to equal(page.first)
          expect(local_media.account).to equal(page.first.account)
          expect(media_urls(local_media)).to eq(urls)
          expect(held_media.status).to equal(page.last)
          expect(held_media.account).to eq(suspended)
          expect(held_media.account).not_to eq(page.last.account)
          expect(held_media).not_to be_discarded
          expect(held_media).to be_on_hold
          expect(media_urls(held_media)).to eq(media_proxy_urls(held))
        end
        expect(ar_queries).to be_empty
      end
      expect(queries.map { |event| event.payload[:label] }).to eq(['HomeStatusPageQueries::Payloads', 'HomeStatusPageQueries::Authors'])
    end

    it 'does not reuse a selected status discarded before the payload was loaded', :aggregate_failures do
      media = Fabricate(:media_attachment, status: original)
      media.update_column(:account_id, nil)
      status = Status.find(original.id)
      StatusFixture.write_row(original, deleted_at: Time.current)

      queries = capture_notifications('sql.active_record') do
        described_class.preload([status], render_media: true)
        attachment = status.media_attachments.sole
        expect(attachment.status).to be_nil
        expect(attachment.account).to be_nil
        expect(attachment).to be_discarded
        expect(media_urls(attachment)).to eq(media_proxy_urls(media))
      end
      expect(queries).to be_empty
    end

    it 'batches missing targets from an already-loaded attachment snapshot', :aggregate_failures do
      owner = Fabricate(:account)
      prior_status = Fabricate(:status)
      first = Fabricate(:media_attachment, account: owner, status: prior_status)
      second = Fabricate(:media_attachment, account: owner, status: prior_status)
      attachment_snapshot = MediaAttachment.by_ids([first.id, second.id])
      prior_status.delete
      Account.by_ids(owner.id).each(&:delete)
      status = Status.find(original.id)
      status.preload_media_attachments(attachment_snapshot)
      queries = capture_notifications('sql.qsql') { described_class.preload([status], render_media: true) }
      expect(queries.map { |event| event.payload[:label] }.count('HomeStatusPageQueries::Related')).to eq(1)

      queries = capture_notifications('sql.active_record') do
        expect(status.media_attachments).to eq(attachment_snapshot)
        attachment_snapshot.each do |attachment|
          expect(attachment.status).to be_nil
          expect(attachment.account).to be_nil
          expect(attachment).to be_discarded
          expect(media_urls(attachment)).to eq(media_proxy_urls(attachment))
        end
      end
      expect(queries).to be_empty
    end

    it 'uses the actual suspended owner and excludes a concurrently discarded media target', :aggregate_failures do
      other = Fabricate(:status)
      suspended = Fabricate(:account, suspended_at: Time.current)
      first = Fabricate(:media_attachment, status: original, account: suspended)
      second = Fabricate(:media_attachment, status: other)
      page = [Status.find(original.id), Status.find(other.id)]
      StatusFixture.write_row(other, deleted_at: Time.current)

      described_class.preload(page, render_media: true)
      queries = capture_notifications('sql.qsql') do
        first_media, second_media = page.map { |status| status.media_attachments.sole }
        expect(first_media.account).to eq(suspended)
        expect(first_media.status).to eq(original)
        expect(second_media.status).to be_nil
        expect(second_media).to be_discarded
        expect(media_urls(first_media)).to eq(media_proxy_urls(first))
        expect(media_urls(second_media)).to eq(media_proxy_urls(second))
      end
      expect(queries).to be_empty
    end

    it 'preloads both fallback associations on the rendering connection for replica pages', :aggregate_failures do
      other = Fabricate(:status)
      owner = Fabricate(:account)
      first = Fabricate(:media_attachment, status: original, account: owner)
      second = Fabricate(:media_attachment, status: other)
      page = [Status.find(original.id), Status.find(other.id)]
      allow(DatabaseHelper).to receive(:replica_enabled?).and_return(true)

      described_class.preload(page, render_media: true)
      first_media, second_media = page.map { |status| status.media_attachments.sole }
      expect(first_media).not_to be_account_loaded
      expect(second_media.status).to eq(other)
      owner.update_column(:suspended_at, Time.current)
      StatusFixture.write_row(other, deleted_at: Time.current)

      queries = capture_notifications('sql.qsql') { described_class.preload_render_quote_accounts(page, render_media: true) }
      expect(queries.map { |event| event.payload[:label] }).to contain_exactly('HomeStatusPageQueries::Authors', 'HomeStatusPageQueries::Related')
      queries = capture_notifications('sql.active_record') do
        expect(first_media.account).to eq(owner)
        expect(first_media.account).to be_suspended
        expect(media_urls(first_media)).to eq(media_proxy_urls(first))
        expect(second_media.status).to be_nil
        expect(second_media).to be_discarded
        expect(media_urls(second_media)).to eq(media_proxy_urls(second))
      end
      expect(queries).to be_empty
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
      original.add_tag(tag)
      PreviewCardsStatus.attach!(status: original, preview_card: card, url: 'https://example.test/original')

      status = described_class.preload([Status.find(original.id)]).sole

      expect(status.tags).to eq([tag])
      expect(status.preview_card).to eq(card)
      expect(status.preview_card).to have_attributes(author_account: author, original_url: 'https://example.test/original')
    end

    it 'preloads tagged collections and keeps unresolved tags unresolved', :aggregate_failures do
      collection = Fabricate(:collection)
      Posting::TaggedCollections.attach_collections(original, [collection])
      Posting::TaggedCollections.attach_collections(original, [Collection.new(id: 0)])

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
      urls = media_urls(MediaAttachment.find(media.id))
      media.update_column(:description, 'updated caption')

      described_class.preload_render_quote_accounts(page)
      described_class.preload_render_quotes(page, nil, render_media: true)

      queries = capture_notifications('sql.active_record') do
        expect(quoted.account).to eq(target.account)
        expect(quoted.active_mentions.map(&:account_id)).to eq([mention.account_id])
        attachment = quoted.media_attachments.sole
        expect(attachment.description).to eq('original caption')
        expect(attachment.status).to equal(quoted)
        expect(attachment.account).to eq(media.account)
        expect(media_urls(attachment)).to eq(urls)
        expect(quoted.quote.quoted_status.account_id).to eq(nested.account_id)
        expect(quoted.quote.quoted_status.account).to eq(nested.account)
      end
      expect(queries).to be_empty
    end

    it 'loads only missing quoted filter inputs and uses the stock attachment order', :aggregate_failures do
      media = Fabricate(:media_attachment, status: original, description: 'caption')
      StatusFixture.write_row(original, ordered_media_attachment_ids: [media.id])
      status = Status.find(original.id)
      described_class.preload_filter_inputs([status])

      expect(status).to be_poll_loaded
      expect(status).to be_media_attachments_loaded
      expect(status.ordered_media_attachments).to eq([media])
      expect(status.searchable_text).to include('caption')
    end
  end

  def media_urls(attachment)
    serializer = REST::MediaAttachmentSerializer.new(attachment)
    [serializer.url, serializer.preview_url]
  end

  def media_proxy_urls(attachment)
    serializer = REST::MediaAttachmentSerializer.new(attachment)
    %i(original small).map { |style| serializer.media_proxy_url(attachment.id, style) }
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
