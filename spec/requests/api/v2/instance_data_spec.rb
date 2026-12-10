# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Instance metadata reads' do
  include_context 'with API authentication', oauth_scopes: 'read'

  def seed_site_configuration
    account = Fabricate(:account, username: 'site_admin', display_name: 'Site Admin', note: 'Visit https://example.com/', statuses_count: 23)
    Setting.site_contact_username = " @SITE_ADMIN@#{Rails.configuration.x.local_domain}/ "
    Setting.site_contact_email = 'admin@example.com'
    Setting.site_title = 'Seeded instance'
    Setting.registrations_mode = 'approved'
    Setting.require_invite_text = true
    thumbnail = Fabricate(:site_upload, var: 'thumbnail')
    Fabricate(:site_upload, var: 'app_icon')
    Fabricate(:terms_of_service, effective_date: 1.week.from_now.to_date)
    [account, thumbnail]
  end

  def read_instance(native: false, request_headers: {}, path: api_v2_instance_path)
    dispatch = []
    queries = []
    observer = lambda do |name, *args|
      payload = args.last
      if name == 'sql.qsql'
        queries << payload.fetch(:label).to_s
      else
        dispatch << payload.slice(:endpoint, :path, :reason)
      end
    end
    request_headers = request_headers.merge('X-Qsql-Native' => '1') if native
    ActiveSupport::Notifications.subscribed(observer, /\A(?:native\.web_client_read|sql\.qsql)\z/) do
      get path, headers: request_headers
    end

    snapshot = [response.status, response.body, response.headers.values_at('Link', 'Content-Type', 'ETag', 'Cache-Control', 'Vary')]
    [snapshot, dispatch, queries]
  end

  def clear_instance_response_cache
    Rails.cache.delete("api/v2/instances/show:#{InstancePresenter.new.cache_key}")
  end

  def expect_instance_parity(cold: false, contact: false)
    clear_instance_response_cache
    stock, stock_dispatch, stock_queries = read_instance
    clear_instance_response_cache
    yield if block_given?
    native, native_dispatch, native_queries = read_instance(native: true)

    expect(stock.first).to eq(200)
    expect(stock_dispatch).to be_empty
    expect(stock_queries).to be_empty
    expect(native).to eq(stock)
    expect(native_dispatch).to eq([{ endpoint: :instance, path: :native, reason: :supported }])
    expect(native_queries).to include('NativeInstanceQueries::Rules', 'NativeInstanceQueries::TermsPresent')
    if cold
      expect(native_queries).to include('NativeInstanceQueries::Settings', 'NativeInstanceQueries::Uploads')
    else
      expect(native_queries).to_not include('NativeInstanceQueries::Settings', 'NativeInstanceQueries::Uploads')
    end
    expect(native_queries.count('NativeInstanceQueries::Contact')).to eq(contact ? 1 : 0)
    JSON.parse(stock[1])
  end

  it 'serializes persisted settings, site uploads, contact, rules, and upcoming terms' do
    account, thumbnail = seed_site_configuration
    later = Fabricate(:rule, priority: 2, text: 'Second rule')
    earlier = Fabricate(:rule, priority: 1, text: 'First rule', hint: 'More details')
    earlier.translations.create!(language: 'fr', text: 'Première règle')
    earlier.translations.create!(language: 'de', text: 'Erste Regel', hint: 'Weitere Angaben')
    Fabricate(:rule, priority: 0, deleted_at: Time.current)
    Rails.cache.clear
    Rails.cache.write('active_user_count/4', 17)

    body = expect_instance_parity(cold: true, contact: true) do
      Rails.cache.clear
      Rails.cache.write('active_user_count/4', 17)
    end
    expect(expect_instance_parity(contact: true)).to eq(body)

    expect(body).to include(
      'title' => 'Seeded instance',
      'usage' => { 'users' => { 'active_month' => 17 } },
      'contact' => { 'email' => 'admin@example.com', 'account' => a_hash_including('id' => account.id.to_s, 'statuses_count' => 23, 'display_name' => 'Site Admin') },
      'thumbnail' => a_hash_including('url' => a_string_including(thumbnail.file_file_name)),
      'icon' => a_collection_including(a_hash_including('src' => a_string_including('/36/utah_teapot.png'))),
      'configuration' => a_hash_including('urls' => a_hash_including('terms_of_service' => a_string_ending_with('/terms-of-service'))),
      'registrations' => a_hash_including('enabled' => true, 'approval_required' => true, 'reason_required' => true),
      'rules' => [
        { 'id' => earlier.id.to_s, 'text' => earlier.text, 'hint' => earlier.hint, 'translations' => { 'de' => { 'text' => 'Erste Regel', 'hint' => 'Weitere Angaben' }, 'fr' => { 'text' => 'Première règle', 'hint' => '' } } },
        { 'id' => later.id.to_s, 'text' => later.text, 'hint' => '', 'translations' => {} },
      ]
    )
    expect(body.fetch('rules').first.fetch('translations').keys).to eq(%w(de fr))
    expect(response.headers['Cache-Control']).to include('max-age=300', 'public', 'stale-while-revalidate=30', 'stale-if-error=86400')
  end

  it 'uses the same cached response with or without authentication' do
    rule = Fabricate(:rule, text: 'Original rule')

    stock, = read_instance
    etag = response.headers.fetch('ETag')
    rule.update!(text: 'Updated rule')

    snapshot, dispatch, queries = read_instance(native: true, request_headers: headers)
    expect(snapshot).to eq(stock)
    expect(response.headers['ETag']).to eq(etag)
    expect(dispatch).to eq([{ endpoint: :instance, path: :fallback, reason: :response_cache_hit }])
    expect(queries).to be_empty

    get api_v2_instance_path, headers: headers.merge('If-None-Match' => etag, 'X-Qsql-Native' => '1')
    expect(response).to have_http_status(304)
  end

  context 'with committed browser fixtures', :clean_committed_records, use_transactional_tests: false do
    before do
      allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
      token.update!(last_used_at: Time.current)
      ApplicationRecord.connection_pool.release_connection
    end

    it 'preserves cold settings, translated rules, terms, campaign, and active users with default assets' do
      travel_to(Time.utc(2026, 12, 10, 12)) do
        token.update!(last_used_at: Time.current)
        Setting.site_title = 'Browser instance'
        Setting.site_contact_email = 'admin@example.com'
        Setting.registrations_mode = 'none'
        Setting.closed_registrations_message = 'Try **another** server.'
        Setting.wrapstodon = true
        Fabricate(:rule, priority: 1, text: 'Keep the peace').translations.create!(language: 'fr', text: 'Pas de conflit')
        Fabricate(:rule, priority: 0, deleted_at: Time.current)
        Fabricate(:terms_of_service, effective_date: 1.week.from_now.to_date)

        Rails.cache.clear
        Rails.cache.write('active_user_count/4', 17)
        stock, = read_instance(request_headers: headers.merge('Cookie' => 'other=1'))
        Rails.cache.clear
        Rails.cache.write('active_user_count/4', 17)

        ApplicationRecord.connection_pool.release_connection
        expect(Rule).not_to receive(:instantiate)
        expect(RuleTranslation).not_to receive(:instantiate)
        cold, dispatch, queries = read_instance(request_headers: headers)
        expect(cold).to eq(stock)
        expect(dispatch).to eq([{ endpoint: :instance, path: :native, reason: :supported }])
        expect(queries).to include('NativeApiAuthQueries::RequestToken', 'NativeInstanceQueries::Rules', 'NativeInstanceQueries::TermsPresent', 'NativeInstanceQueries::Settings', 'NativeInstanceQueries::Uploads')
        expect(response.parsed_body).to include(title: 'Browser instance', wrapstodon: 2026, usage: { users: { active_month: 17 } })

        warm, dispatch, queries = read_instance(request_headers: headers)
        expect(warm).to eq(stock)
        expect(dispatch).to eq([{ endpoint: :instance, path: :fallback, reason: :response_cache_hit }])
        expect(queries.grep(/\ANativeInstanceQueries::/)).to be_empty
      end
    end

    it 'renders a configured contact with the stock serializer on a response cache miss' do
      contact = Fabricate(:account, username: 'browser_contact', statuses_count: 23)
      Setting.site_contact_username = 'browser_contact'
      Rails.cache.clear
      Rails.cache.write('active_user_count/4', 17)
      stock, = read_instance(request_headers: headers.merge('Cookie' => 'other=1'))
      Rails.cache.clear
      Rails.cache.write('active_user_count/4', 17)

      ApplicationRecord.connection_pool.release_connection
      candidate, dispatch, queries = read_instance(request_headers: headers)
      expect(candidate).to eq(stock)
      expect(dispatch).to eq([{ endpoint: :instance, path: :fallback, reason: :unsupported_instance_snapshot }])
      expect(queries).not_to include('NativeInstanceQueries::Contact')
      expect(response.parsed_body.dig(:contact, :account)).to include(id: contact.id.to_s, statuses_count: 23)

      clear_instance_response_cache
      ApplicationRecord.connection_pool.release_connection
      cached, dispatch, queries = read_instance(request_headers: headers)
      expect(cached).to eq(stock)
      expect(dispatch).to eq([{ endpoint: :instance, path: :fallback, reason: :unsupported_instance_snapshot }])
      expect(queries.grep(/\ANativeInstanceQueries::/)).to be_empty
    end
  end

  it 'keeps unsupported request variants on stock without issuing qsql' do
    Fabricate(:rule)
    path = "#{api_v2_instance_path}?unused=1"
    stock, = read_instance(path:)
    clear_instance_response_cache
    candidate, dispatch, queries = read_instance(native: true, path:)

    expect(candidate).to eq(stock)
    expect(dispatch).to eq([{ endpoint: :instance, path: :fallback, reason: :unsupported_params }])
    expect(queries).to be_empty
  end

  context 'with limited federation' do
    around do |example|
      config = Rails.configuration.x.mastodon
      original = config.limited_federation_mode
      config.limited_federation_mode = true
      example.run
    ensure
      config.limited_federation_mode = original
    end

    it 'leaves disabled account rejection and its headers in stock callbacks' do
      user.account.update!(suspended_at: Time.current)
      stock, = read_instance(request_headers: headers)
      candidate, dispatch, queries = read_instance(native: true, request_headers: headers)

      expect(stock.first).to eq(403)
      expect(candidate).to eq(stock)
      expect(dispatch).to be_empty
      expect(queries).to be_empty
    end
  end

  it 'uses stock matching for remote and invalid contact handles' do
    remote = Fabricate(:remote_account, username: 'site_admin', domain: 'remote.example')
    Fabricate(:account, username: 'site_admin')
    Setting.site_contact_username = '@SITE_ADMIN@REMOTE.EXAMPLE'

    expect(expect_instance_parity(contact: true).dig('contact', 'account', 'id')).to eq(remote.id.to_s)

    Setting.site_contact_username = 'site_admin@handle.invalid'
    expect(expect_instance_parity.dig('contact', 'account')).to be_nil
  end

  it 'serializes kept rules and translations in stock order across seeded variations' do
    rng = Random.new(42_421)
    5.times do
      rules = Array.new(rng.rand(2..6)) do |index|
        rule = Fabricate(:rule, priority: rng.rand(0..2), text: "Rule #{index}: café & <tea> ☕", deleted_at: (Time.current if rng.rand(4).zero?))
        %w(de en es fr ja).sample(rng.rand(0..4), random: rng).each do |language|
          rule.translations.create!(language:, text: "#{language}: café ☕", hint: "#{language} & tea")
        end
        rule
      end
      expected = rules.reject(&:discarded?).sort_by { |rule| [rule.priority, rule.id] }
      body = expect_instance_parity

      expect(body.fetch('rules').pluck('id')).to eq(expected.map { |rule| rule.id.to_s })
      expect(body.fetch('rules').map { |rule| rule.fetch('translations').keys }).to eq(expected.map { |rule| rule.translations.pluck(:language) })

      Rule.destroy_all
      Rails.cache.clear
    end
  end
end
