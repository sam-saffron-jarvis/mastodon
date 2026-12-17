# frozen_string_literal: true

require_relative '../../app/lib/native_timeline/content_cache'

RSpec.describe NativeTimeline::ContentCache do
  subject(:cache) { described_class.new }

  let(:version) { Time.utc(2026, 12, 7) }
  let(:status) { { id: 42, updated_at: version, edited_at: nil, text: 'hello', local: true, quoted: false } }
  let(:profile) { { id: 42, updated_at: version, text: 'hello', local: false, kind: :note } }

  it 'hits only the exact status identity, version, input, and local mode' do
    expect(cache.fetch_status(**status) { '<p>hello</p>' }).to eq('<p>hello</p>')
    expect(cache.fetch_status(**status) { raise 'formatted again' }).to eq('<p>hello</p>')

    [{ id: 43 }, { updated_at: version + Rational(1, 1_000_000) }, { edited_at: version }, { text: 'edited' }, { local: false }].each do |change|
      expect(cache.fetch_status(**status, **change) { 'fresh' }).to eq('fresh')
    end
  end

  it 'isolates account/profile content from status content, and each formatting branch' do
    expect(cache.fetch_status(**status, local: false) { 'status' }).to eq('status')
    expect(cache.fetch_profile(**profile) { 'bio' }).to eq('bio')
    expect(cache.fetch_profile(**profile) { raise 'formatted again' }).to eq('bio')
    expect(cache.fetch_profile(**profile, kind: :field) { 'field' }).to eq('field')
    expect(cache.fetch_profile(**profile, kind: :verified_field) { 'verified' }).to eq('verified')
  end

  it 'keys profile fragments on the raw input, account version, and formatter options' do
    field = profile.merge(local: true, kind: :field, multiline: false, with_rel_me: true, with_domains: true)
    expect(cache.fetch_profile(**field) { 'with rel me' }).to eq('with rel me')
    expect(cache.fetch_profile(**field) { raise 'formatted again' }).to eq('with rel me')
    expect(cache.fetch_profile(**field, with_rel_me: false) { 'no rel me' }).to eq('no rel me')
    expect(cache.fetch_profile(**field, text: 'new field') { 'new field' }).to eq('new field')
    expect(cache.fetch_profile(**field, updated_at: version + 1) { 'new version' }).to eq('new version')
  end

  it 'does not reuse local status or profile formatting when account resolution or routing can change' do
    %w(@alice ＠alice #mastodon ＃mastodon).each do |text|
      expect(cache.fetch_status(**status, text:) { 'first target' }).to eq('first target')
      expect(cache.fetch_status(**status, text:) { 'changed target' }).to eq('changed target')
      expect(cache.fetch_profile(**profile, text:, local: true) { 'first target' }).to eq('first target')
      expect(cache.fetch_profile(**profile, text:, local: true) { 'changed target' }).to eq('changed target')
    end
  end

  it 'never uses otherwise identical cached HTML for a local status with a quote' do
    expect(cache.fetch_status(**status) { 'no quote' }).to eq('no quote')
    expect(cache.fetch_status(**status, quoted: true) { 'old link' }).to eq('old link')
    expect(cache.fetch_status(**status, quoted: true) { 'new link' }).to eq('new link')
    expect(cache.fetch_status(**status) { raise 'formatted again' }).to eq('no quote')
  end

  it 'reuses remote markup with embedded mention and hashtag links' do
    text = '<p><a href="https://example.com/@alice">@alice</a> #mastodon</p>'
    expect(cache.fetch_status(**status, text:, local: false) { text }).to eq(text)
    expect(cache.fetch_status(**status, text:, local: false) { raise 'formatted again' }).to eq(text)
  end

  it 'bypasses missing versions, unknown options, and oversized entries' do
    huge_text = 'x' * described_class::MAX_ENTRY_BYTES
    2.times do |attempt|
      expect(cache.fetch_status(**status, updated_at: nil) { attempt.to_s }).to eq(attempt.to_s)
      expect(cache.fetch_status(**status, text: huge_text) { attempt.to_s }).to eq(attempt.to_s)
      expect(cache.fetch_status(**status) { huge_text + attempt.to_s }).to end_with(attempt.to_s)
      expect(cache.fetch_profile(**profile, preloaded_accounts: []) { attempt.to_s }).to eq(attempt.to_s)
    end
  end

  it 'snapshots text and fragments without exposing mutable shared strings' do
    text = +'hello'
    html = +'<p>hello</p>'
    cache.fetch_status(**status, text:) { html }
    text.replace('changed input')
    html.replace('changed output')

    hit = cache.fetch_status(**status) { raise 'formatted again' }
    expect(hit).to eq('<p>hello</p>')
    hit.replace('changed hit')
    expect(cache.fetch_status(**status) { raise 'formatted again' }).to eq('<p>hello</p>')
  end

  it 'evicts older entries at the configured bound' do
    small_cache = described_class.new(max_entries: 2)
    3.times { |id| small_cache.fetch_status(**status, id:) { "row #{id}" } }

    expect(small_cache.fetch_status(**status, id: 1) { raise 'formatted again' }).to eq('row 1')
    expect(small_cache.fetch_status(**status, id: 0) { 'formatted again' }).to eq('formatted again')
  end

  it 'shares cached entries across threads without confusing concurrent keys' do
    shared = described_class.new(max_entries: 2)
    args = status
    shared.fetch_status(**args) { 'shared value' }
    expect(Thread.new { shared.fetch_status(**args) { raise 'formatted again' } }.value).to eq('shared value')

    threads = 4.times.map do |thread|
      Thread.new do
        50.times.all? do |id|
          text = "thread #{thread} item #{id}"
          shared.fetch_status(**args, id:, text:) { "<p>#{text}</p>" } == "<p>#{text}</p>"
        end
      end
    end
    expect(threads.map(&:value)).to all(be(true))
  end
end
