# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Account status pages' do
  include_context 'with API authentication', oauth_scopes: 'read:statuses'

  let(:account) { Fabricate(:account) }
  let(:path) { "/api/v1/accounts/#{account.id}/statuses" }

  def status_ids(query, request_headers: headers)
    get "#{path}?#{query}", headers: request_headers
    expect(response).to have_http_status(200)
    response.parsed_body.pluck(:id)
  end

  it 'renders the authorized page without hydrating statuses or reading reply parents', :aggregate_failures do
    parent = Fabricate(:status)
    reply = Fabricate(:status, account:, thread: parent, text: 'A public reply')
    Fabricate(:bookmark, status: reply, account: user.account)
    request_headers = headers
    allow(Status).to receive(:instantiate).and_call_original
    events = capture_notifications('sql.qsql') { get path, headers: request_headers }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.sole).to include(id: reply.id.to_s, in_reply_to_id: parent.id.to_s, bookmarked: true)
    expect(events.map { |event| event.payload[:label] }).not_to include('HomeStatusPageQueries::Related')
    expect(Status).not_to have_received(:instantiate)
  end

  it 'matches the model response for logged-in and anonymous readers of a boosted quote' do
    quote = Fabricate(:quote, state: :accepted)
    Fabricate(:status, account:, reblog: quote.status)
    Fabricate(:favourite, status: quote.quoted_status, account: user.account)
    [headers, {}].each do |request_headers|
      ClimateControl.modify(REPLICA_DB_NAME: 'configured') { get path, headers: request_headers }
      expect(response).to have_http_status(:ok)
      expected = response.parsed_body
      expect(expected.sole.dig(:reblog, :quote, :quoted_status, :id)).to eq(quote.quoted_status_id.to_s)
      get path, headers: request_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(expected)
    end
  end

  it 'omits filter and unverified attribution fields on public cards only for guests' do
    post = Fabricate(:status, account:)
    card = Fabricate(:preview_card, unverified_author_account_id: user.account_id, image: nil)
    PreviewCardsStatus.attach!(status: post, preview_card: card, url: 'https://preview.example/original')

    get path, headers: headers
    expect(response.parsed_body.sole).to include(filtered: [], card: include(missing_attribution: true))
    get path
    guest = response.parsed_body.sole
    expect(guest).not_to have_key(:filtered)
    expect(guest.fetch(:card)).not_to have_key(:missing_attribution)
  end

  it 'checks the nested author outside the page before exposing a shallow quote ID' do
    inner, middle = Fabricate.times(2, :status)
    Fabricate(:quote, status: middle, quoted_status: inner, state: :accepted)
    Fabricate(:quote, status: Fabricate(:status, account:), quoted_status: middle, state: :accepted)
    get path, headers: headers
    expect(response.parsed_body.sole.dig(:quote, :quoted_status, :quote)).to eq('state' => 'accepted', 'quoted_status_id' => inner.id.to_s)

    inner.account.block!(user.account)
    get path, headers: headers
    expect(response.parsed_body.sole.dig(:quote, :quoted_status, :quote)).to eq('state' => 'unauthorized', 'quoted_status_id' => nil)
  end

  it 'includes self-replies and boosts, but not replies to others or direct posts in the profile' do
    original = Fabricate(:status, account:)
    self_reply = Fabricate(:status, account:, thread: original)
    other = Fabricate(:status)
    Fabricate(:status, account:, thread: other)
    boost = Fabricate(:status, account:, reblog: other)
    private_post = Fabricate(:status, account:, visibility: :private)
    direct_post = Fabricate(:status, account:, visibility: :direct)
    limited_post = Fabricate(:status, account:, visibility: :limited)
    [private_post, direct_post, limited_post].each { |status| Fabricate(:mention, account: user.account, status:) }

    expect(status_ids('exclude_replies=true&exclude_direct=true')).to eq([private_post, boost, self_reply, original].map { |status| status.id.to_s })
    expect(status_ids('exclude_replies=true&exclude_reblogs=false&exclude_direct=true')).to eq([private_post, boost, self_reply, original].map { |status| status.id.to_s })
    expect(status_ids('exclude_replies=true&exclude_reblogs=true&exclude_direct=true')).to eq([private_post, self_reply, original].map { |status| status.id.to_s })
    expect(status_ids('exclude_replies=true&exclude_direct=false')).to eq([limited_post, direct_post, private_post, boost, self_reply, original].map { |status| status.id.to_s })
    expect(status_ids('exclude_replies=true&exclude_direct=true', request_headers: {})).to eq([boost, self_reply, original].map { |status| status.id.to_s })
  end

  context 'with an author or follower as viewer' do
    let(:account) { user.account }

    it 'keeps private posts but excludes direct and limited posts' do
      public_post = Fabricate(:status, account:)
      private_post = Fabricate(:status, account:, visibility: :private)
      direct_post = Fabricate(:status, account:, visibility: :direct)
      limited_post = Fabricate(:status, account:, visibility: :limited)
      follower = Fabricate(:user).account
      follower.follow!(account)
      [direct_post, limited_post].each { |status| Fabricate(:mention, account: follower, status:) }
      follower_token = Fabricate(:accessible_access_token, resource_owner_id: follower.user.id, scopes: 'read:statuses')

      expect(status_ids('exclude_direct=true')).to eq([private_post.id.to_s, public_post.id.to_s])
      expect(status_ids('exclude_direct=true', request_headers: { 'Authorization' => "Bearer #{follower_token.token}" })).to eq([private_post.id.to_s, public_post.id.to_s])
    end
  end

  it 'keeps the plain profile pin order but uses status IDs for upward pages and active status filters' do
    tag = Fabricate(:tag)
    first = Fabricate(:status, account:, tags: [tag], media_attachments: [Fabricate(:media_attachment, account:)])
    second = Fabricate(:status, account:, tags: [tag], thread: Fabricate(:status))
    third = Fabricate(:status, account:, tags: [tag], media_attachments: [Fabricate(:media_attachment, account:)])
    Fabricate(:status_pin, account:, status: first, created_at: 1.day.ago)
    Fabricate(:status_pin, account:, status: second, created_at: 3.days.ago)
    Fabricate(:status_pin, account:, status: third, created_at: 2.days.ago)
    query = 'exclude_direct=true&pinned=true'

    expect(status_ids("#{query}&limit=2")).to eq([first.id.to_s, third.id.to_s])
    expect(status_ids("#{query}&exclude_reblogs=false")).to eq([first.id.to_s, third.id.to_s, second.id.to_s])
    expect(status_ids("#{query}&min_id=#{first.id}&limit=1")).to eq([second.id.to_s])
    expect(status_ids("#{query}&tagged=#{tag.name.upcase}&limit=2")).to eq([third.id.to_s, second.id.to_s])
    expect(status_ids("#{query}&exclude_replies=true")).to eq([third.id.to_s, first.id.to_s])
    expect(status_ids("#{query}&exclude_reblogs=true")).to eq([third.id.to_s, second.id.to_s, first.id.to_s])
    expect(status_ids("#{query}&only_media=true")).to eq([third.id.to_s, first.id.to_s])
  end

  it 'preserves cursor precedence, limits, and pagination links' do
    first, second, third, fourth = Fabricate.times(4, :status, account:)
    query = 'exclude_replies=true&exclude_direct=true&limit=1'

    expect(status_ids("#{query}&max_id=#{fourth.id}&since_id=#{first.id}")).to eq([third.id.to_s])
    expect(status_ids("#{query}&max_id=#{fourth.id}&min_id=#{first.id}&since_id=#{third.id}")).to eq([second.id.to_s])
    expect(status_ids("#{query}&max_id=#{first.id}")).to be_empty
  end

  it 'combines attachment presence with the profile filters' do
    attachment = Fabricate(:media_attachment, account:)
    photo = Fabricate(:status, account:, media_attachments: [attachment], ordered_media_attachment_ids: [attachment.id])
    Fabricate(:status, account:)
    Fabricate(:status, account:, media_attachments: [Fabricate(:media_attachment, account:)], ordered_media_attachment_ids: [])
    Fabricate(:status, account:, thread: Fabricate(:status), media_attachments: [Fabricate(:media_attachment, account:)])

    expect(status_ids('only_media=true&limit=40&exclude_replies=true&exclude_direct=true')).to eq([photo.id.to_s])
  end

  it 'keeps visibility and route ownership with unrelated or repeated query parameters' do
    public_post = Fabricate(:status, account:)
    direct_post = Fabricate(:status, account:, visibility: :direct)
    Fabricate(:mention, status: direct_post, account: user.account)
    other = Fabricate(:status)

    expect(status_ids("offset=1&account_id=#{other.account_id}&exclude_direct=true")).to eq([public_post.id.to_s])
    expect(status_ids('exclude_direct=true&%65xclude_direct=false')).to eq([direct_post.id.to_s, public_post.id.to_s])
    expect(status_ids('exclude_direct[]=true')).to eq([public_post.id.to_s])
    expect(status_ids('max_id=')).to eq([direct_post.id.to_s, public_post.id.to_s])
  end

  it 'renders edited status, poll, media and quote payloads together', :aggregate_failures do
    media = Fabricate(:media_attachment, account:)
    status = Fabricate(:status, account:, edited_at: 1.hour.ago, media_attachments: [media], ordered_media_attachment_ids: [media.id])
    quote = Fabricate(:quote, status:, state: :accepted)
    reply = Fabricate(:status, account:, thread: status)
    poll = Fabricate(:poll, account:, status: reply)
    reply.poll = poll
    Posting::Revision.commit!(reply)

    get path, headers: headers

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to match([
      include(id: reply.id.to_s, in_reply_to_id: status.id.to_s, poll: include(id: poll.id.to_s)),
      include(id: status.id.to_s, edited_at: be_present, media_attachments: [include(id: media.id.to_s)], quote: include(quoted_status: include(id: quote.quoted_status_id.to_s))),
    ])
  end

  context 'with media and poll render reads' do
    let(:media_owner) { Fabricate(:account, suspended: true) }
    let(:media) { Fabricate(:media_attachment, account: media_owner) }
    let!(:photo) { Fabricate(:status, account:, media_attachments: [media], ordered_media_attachment_ids: [media.id]) }
    let(:poll_owner) { Fabricate(:remote_account, domain: 'account-status-poll.example') }
    let!(:poll) do
      status = Fabricate(:status, account:)
      Fabricate(:poll, status:, account: poll_owner, options: ['First :account_status_poll:', 'Second']).tap do |record|
        StatusFixture.write_row(status, poll_id: record.id)
      end
    end

    it 'hydrates the media and reads the actual poll owner, emoji misses and fresh viewer votes during rendering', :aggregate_failures do
      emoji = Fabricate(:custom_emoji, domain: poll_owner.domain, shortcode: 'account_status_poll', visible_in_picker: false)
      local_emoji = Fabricate(:custom_emoji, shortcode: 'account_status_author')
      account.update!(display_name: "Author :#{local_emoji.shortcode}:")
      [emoji, local_emoji].each { |item| Rails.cache.delete(EntityCache.instance.to_key(:emoji, item.shortcode, item.domain)) }
      Fabricate(:poll_vote, poll:, choice: 0)
      url = "#{path}?limit=2"
      request_headers = headers

      events = capture_notifications('sql.qsql') { get url, headers: request_headers }
      payload = response.parsed_body.index_by { |status| status[:id] }
      expect(response).to have_http_status(200)
      expect(response.headers['Link']).to be_present
      expect(payload.dig(photo.id.to_s, :media_attachments, 0, :url)).to eq(REST::MediaAttachmentSerializer.new(media).media_proxy_url(media.id, :original))
      expect(payload.dig(poll.status_id.to_s, :poll)).to include(voted: false, own_votes: [], emojis: [include(shortcode: emoji.shortcode, visible_in_picker: false)])
      expect(payload.dig(poll.status_id.to_s, :account, :emojis)).to include(include(shortcode: local_emoji.shortcode))
      labels = events.filter_map { |event| event.payload[:label] }
      expect(labels.grep(/AccountProfiles::Queries::AccountStatuses/).size).to eq(1)
      expect(labels.grep(/HomeStatusPageQueries::Payloads/).size).to eq(1)
      expect(labels).to include('PollVoteQueries::Voted', 'PollVoteQueries::Choices')

      Fabricate(:poll_vote, poll:, account: user.account, choice: 1)
      get url, headers: headers
      expect(response.parsed_body.first[:poll]).to include(voted: true, own_votes: [1])
    end

    it 'does not add viewer attributes or read ballots for an anonymous page' do
      events = capture_notifications('sql.qsql') { get path }

      expect(response).to have_http_status(200)
      payload = response.parsed_body.first[:poll]
      expect(payload).to_not have_key(:voted)
      expect(payload).to_not have_key(:own_votes)
      expect(events.filter_map { |event| event.payload[:label] }).to_not include('PollVoteQueries::Voted', 'PollVoteQueries::Choices')
    end

    it 'skips media and poll queries for an empty page' do
      events = capture_notifications('sql.qsql') do
        get "#{path}?max_id=#{photo.id}", headers: headers
      end

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to eq([])
      expect(events.filter_map { |event| event.payload[:label] }).to_not include('HomeStatusPageQueries::Payloads', 'PollVoteQueries::Voted', 'PollVoteQueries::Choices')
    end

    it 'renders a poll with a replica configured' do
      ClimateControl.modify(REPLICA_DB_NAME: 'configured') { get path, headers: headers }

      expect(response).to have_http_status(200)
      expect(response.parsed_body.first.dig(:poll, :id)).to eq(poll.id.to_s)
    end
  end

  it 'does not expose missing accounts even with the retired render header' do
    get '/api/v1/accounts/0/statuses?exclude_replies=true&exclude_direct=true', headers: headers.merge('X-Qsql-Native' => '1')

    expect(response).to have_http_status(404)
  end

  it 'renders tagged collections through the same status page', :aggregate_failures do
    status = Fabricate(:status, account:)
    collection = Fabricate(:collection, account:)
    Fabricate(:tagged_object, status:, object: collection)

    get "#{path}?exclude_replies=true&exclude_direct=true", headers: headers.merge('X-Qsql-Native' => '1')

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to match([include(id: status.id.to_s, tagged_collections: [include(id: collection.id.to_s)])])
  end
end
