# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quotes::Render, :clean_committed_records, use_transactional_tests: false do
  let(:viewer) { Fabricate(:user).account }
  let(:quoted_author) { Fabricate(:user).account }
  let(:target) { Fabricate(:status, account: quoted_author) }
  let(:quote) { Fabricate(:quote, status: Fabricate(:status, account: viewer), quoted_status: target, state: :accepted) }

  def render_quote(record = quote)
    serialized_record_json(record, REST::QuoteSerializer, options: { scope: viewer.user, scope_name: :current_user }).deep_symbolize_keys
  end

  it 'reads each relationship against the nested post rather than the post wrapping it', :aggregate_failures do
    viewer.mute_conversation!(target.conversation)
    BookmarkRepository.create_or_find!(account: viewer, status: target)
    StatusPins.pin!(account: viewer, status_id: quote.status.id)
    FavouriteService.new.call(viewer, target)
    ReblogService.new.call(viewer, target)

    expect(render_quote).to include(state: 'accepted', quoted_status: a_hash_including(
      id: target.id.to_s, favourited: true, reblogged: true, muted: true, bookmarked: true
    ))
    expect(render_quote.fetch(:quoted_status)).not_to have_key(:pinned)
  end

  it 'renders independently attached images in the stored order', :aggregate_failures do
    media = Array.new(2) { Fabricate(:media_attachment, account_id: target.account_id, status_id: target.id) }
    target.ordered_media_attachment_ids = media.reverse.map(&:id)
    Posting::Revision.commit!(target)

    result = render_quote(Quote.find(quote.id)).dig(:quoted_status, :media_attachments)

    expect(result.pluck(:id)).to eq(media.reverse.map { |item| item.id.to_s })
  end

  it 'uses the Everyone role for a local quoted author with no assigned role', :aggregate_failures do
    everyone = UserRole.everyone
    everyone.update!(highlighted: true, color: '#123123')

    expect(quoted_author.user.role_id).to be_nil
    expect(render_quote.dig(:quoted_status, :account, :roles)).to contain_exactly(
      a_hash_including(id: everyone.id.to_s, color: '#123123')
    )
  end

  it 'renders zero counters from an unsaved target stat without creating a row', :aggregate_failures do
    quote
    StatusFixture.remove_counts(target.status_stat)
    fresh_target = Status.find(target.id)
    fresh_quote = Quote.find(quote.id).preload_quoted_status(fresh_target)

    expect(render_quote(fresh_quote).fetch(:quoted_status)).to include(replies_count: 0, reblogs_count: 0, favourites_count: 0, quotes_count: 0)
    expect(fresh_target.status_stat).to be_new_record
    expect(fresh_target.status_stat.status).to equal(fresh_target)
    expect(StatusStat.for_status(target.id)).to be_nil
  end

  it 'sees a committed pin on a self-quoted post without confusing the post IDs', :aggregate_failures do
    own_quote = Fabricate(:quote, status: Fabricate(:status, account: viewer), quoted_status: Fabricate(:status, account: viewer), state: :accepted)
    expect(render_quote(own_quote).dig(:quoted_status, :pinned)).to be(false)

    on_separate_database_connection(ApplicationRecord) { StatusPins.pin!(account: viewer, status_id: own_quote.quoted_status.id) }

    expect(render_quote(own_quote).dig(:quoted_status, :pinned)).to be(true)
    expect(viewer.pinned?(own_quote.status)).to be(false)
  end
end
