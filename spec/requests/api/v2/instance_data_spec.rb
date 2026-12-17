# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Instance metadata reads' do
  include_context 'with API authentication', oauth_scopes: 'read'

  def seed_site_configuration
    account = Fabricate(:account, username: 'site_admin', display_name: 'Site Admin', note: 'Visit https://example.com/')
    account.create_account_stat!(statuses_count: 23)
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

  def read_instance(request_headers: {}, path: api_v2_instance_path)
    events = capture_notifications('sql.qsql') { get path, headers: request_headers }
    expect(response).to have_http_status(200)
    events.filter_map { |event| event.payload[:label] }.grep(/InstanceMetadata::Queries::/)
  end

  def clear_instance_response_cache
    Rails.cache.delete("api/v2/instances/show:#{InstancePresenter.new.cache_key}")
  end

  it 'serializes persisted settings, site uploads, contact, rules, and upcoming terms' do
    account, thumbnail = seed_site_configuration
    later = Fabricate(:rule, priority: 2, text: 'Second rule')
    earlier = Fabricate(:rule, priority: 1, text: 'First rule', hint: 'More details')
    Fabricate(:rule_translation, rule: earlier, language: 'fr', text: 'Première règle', hint: '')
    Fabricate(:rule_translation, rule: earlier, language: 'de', text: 'Erste Regel', hint: 'Weitere Angaben')
    Fabricate(:rule, priority: 0, deleted_at: Time.current)
    Rails.cache.clear
    Rails.cache.write('active_user_count/4', 17)

    cold = read_instance
    expect(cold).to contain_exactly(*%w(Rules TermsPresent Settings Uploads Contact).map { |name| "InstanceMetadata::Queries::#{name}" })
    body = JSON.parse(response.body)
    clear_instance_response_cache
    warm = read_instance
    expect(warm).to contain_exactly(*%w(Rules TermsPresent Contact).map { |name| "InstanceMetadata::Queries::#{name}" })
    expect(JSON.parse(response.body)).to eq(body)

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

  it 'uses the same cached response and ETag with or without authentication', :aggregate_failures do
    rule = Fabricate(:rule, text: 'Original rule')

    read_instance
    public_body = response.body
    etag = response.headers.fetch('ETag')
    rule.update!(text: 'Updated rule')

    expect(read_instance(request_headers: headers)).to be_empty
    expect(response.body).to eq(public_body)
    expect(response.headers['ETag']).to eq(etag)

    get api_v2_instance_path, headers: headers.merge('If-None-Match' => etag)
    expect(response).to have_http_status(304)
  end

  it 'renders translated rules, terms, campaign, and active users with default assets', :aggregate_failures do
    travel_to(Time.utc(2026, 12, 10, 12)) do
      Setting.site_title = 'Browser instance'
      Setting.site_contact_email = 'admin@example.com'
      Setting.registrations_mode = 'none'
      Setting.closed_registrations_message = 'Try **another** server.'
      Setting.wrapstodon = true
      rule = Fabricate(:rule, priority: 1, text: 'Keep the peace')
      Fabricate(:rule_translation, rule:, language: 'fr', text: 'Pas de conflit', hint: '')
      Fabricate(:rule, priority: 0, deleted_at: Time.current)
      Fabricate(:terms_of_service, effective_date: 1.week.from_now.to_date)
      Rails.cache.clear
      Rails.cache.write('active_user_count/4', 17)

      read_instance(request_headers: headers)

      body = response.parsed_body
      expect(body).to include(title: 'Browser instance', wrapstodon: 2026, usage: { users: { active_month: 17 } })
      expect(body[:rules]).to match([include(text: 'Keep the peace', translations: { fr: { text: 'Pas de conflit', hint: '' } })])
      expect(body[:registrations]).to include(enabled: false, message: include('<strong>another</strong>'))
      expect(body.dig(:contact, :account)).to be_nil
      expect(body[:icon]).to be_present
    end
  end

  it 'ignores unrelated query fields and the retired renderer header' do
    Fabricate(:rule)
    read_instance
    expected = response.parsed_body
    clear_instance_response_cache

    read_instance(path: "#{api_v2_instance_path}?unused=1", request_headers: { 'X-Qsql-Native' => '1' })

    expect(response.parsed_body).to eq(expected)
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

    it 'rejects disabled bearer owners before reading public metadata' do
      user.account.update!(suspended_at: Time.current)

      events = capture_notifications('sql.qsql') { get api_v2_instance_path, headers: headers }

      expect(response).to have_http_status(403)
      expect(events.filter_map { |event| event.payload[:label] }.grep(/InstanceMetadata::Queries::/)).to be_empty
    end
  end

  it 'uses stock matching for remote and invalid contact handles' do
    remote = Fabricate(:remote_account, username: 'site_admin', domain: 'remote.example')
    Fabricate(:account, username: 'site_admin')
    Setting.site_contact_username = '@SITE_ADMIN@REMOTE.EXAMPLE'

    expect(read_instance).to include('InstanceMetadata::Queries::Contact')
    expect(response.parsed_body.dig(:contact, :account, :id)).to eq(remote.id.to_s)

    Setting.site_contact_username = 'site_admin@handle.invalid'
    clear_instance_response_cache
    expect(read_instance).not_to include('InstanceMetadata::Queries::Contact')
    expect(response.parsed_body.dig(:contact, :account)).to be_nil
  end

  it 'serializes kept rules and translations in stock order across seeded variations' do
    rng = Random.new(42_421)
    5.times do
      rules = Array.new(rng.rand(2..6)) do |index|
        rule = Fabricate(:rule, priority: rng.rand(0..2), text: "Rule #{index}: café & <tea> ☕", deleted_at: (Time.current if rng.rand(4).zero?))
        %w(de en es fr ja).sample(rng.rand(0..4), random: rng).each do |language|
          Fabricate(:rule_translation, rule:, language:, text: "#{language}: café ☕", hint: "#{language} & tea")
        end
        rule
      end
      expected = rules.reject(&:discarded?).sort_by { |rule| [rule.priority, rule.id] }
      read_instance
      body = JSON.parse(response.body)

      expect(body.fetch('rules').pluck('id')).to eq(expected.map { |rule| rule.id.to_s })
      expect(body.fetch('rules').map { |rule| rule.fetch('translations').keys }).to eq(expected.map { |rule| rule.translations.map(&:language).sort })

      rules.each(&:destroy)
      Rails.cache.clear
    end
  end
end
