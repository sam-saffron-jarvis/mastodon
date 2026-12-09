# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeApiAuth do
  describe '.bookmark_creation_request?' do
    let(:path) { '/api/v1/statuses/42/bookmark' }
    let(:request_env) do
      Rack::MockRequest.env_for(path, method: :post,
                                    'REQUEST_URI' => path,
                                    'HTTP_AUTHORIZATION' => 'Bearer a-valid.bearer')
    end

    around do |example|
      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil) { example.run }
    end

    it 'admits the same canonical shape before and after routing without opt-in', :aggregate_failures do
      expect(described_class.bookmark_creation_request?(rack_request)).to be(true)
      expect(described_class.bookmark_creation_request?(routed_request)).to be(true)
      expect(described_class.bookmark_creation_request?(routed_request(status_id: '43'))).to be(false)
    end

    it 'declines requests when qsql boot is disabled' do
      ClimateControl.modify(QSQL_SKIP_BOOT: '1') do
        expect(described_class.bookmark_creation_request?(rack_request)).to be(false)
      end
    end

    it 'declines alternate or unproven raw targets, even when PATH_INFO is canonical', :aggregate_failures do
      [nil, "#{path}?", "#{path}/", "https://example.com#{path}", path.sub('/42/', '/%34%32/'), path.sub('/42/', '//42/')].each do |target|
        expect(described_class.bookmark_creation_request?(rack_request('REQUEST_URI' => target))).to be(false)
      end
      [path.sub('/42/', '/042/'), path.sub('/42/', '/9223372036854775808/')].each do |target|
        expect(described_class.bookmark_creation_request?(rack_request('REQUEST_URI' => target, 'PATH_INFO' => target))).to be(false)
      end
      expect(described_class.bookmark_creation_request?(rack_request('ORIGINAL_FULLPATH' => "#{path}/"))).to be(false)
      expect(described_class.bookmark_creation_request?(rack_request('SCRIPT_NAME' => '/proxy'))).to be(false)
    end

    it 'declines other bearer syntax, session cookies, parameters, and method overrides', :aggregate_failures do
      [
        { 'HTTP_AUTHORIZATION' => 'bearer a-valid.bearer' },
        { 'HTTP_AUTHORIZATION' => 'Bearer  a-valid.bearer' },
        { 'HTTP_AUTHORIZATION' => 'Bearer a-valid.bearer, Basic another' },
        { 'HTTP_COOKIE' => 'session=example' },
        { 'QUERY_STRING' => 'access_token=other' },
        { 'REQUEST_METHOD' => 'GET' },
        { 'HTTP_X_HTTP_METHOD_OVERRIDE' => 'POST' },
        { 'rack.methodoverride.original_method' => 'PATCH' },
      ].each do |headers|
        expect(described_class.bookmark_creation_request?(rack_request(headers))).to be(false)
      end
    end

    it 'declines body framing or input that does not prove an empty request without reading it', :aggregate_failures do
      expect(described_class.bookmark_creation_request?(rack_request('CONTENT_LENGTH' => '0', 'rack.input' => StringIO.new))).to be(true)
      expect(described_class.bookmark_creation_request?(rack_request('CONTENT_LENGTH' => '1'))).to be(false)
      expect(described_class.bookmark_creation_request?(rack_request('HTTP_TRANSFER_ENCODING' => 'chunked'))).to be(false)
      expect(described_class.bookmark_creation_request?(rack_request('CONTENT_LENGTH' => '0', 'rack.input' => StringIO.new('x')))).to be(false)
      Tempfile.create('decoded-bookmark-body') do |input|
        expect(described_class.bookmark_creation_request?(rack_request('CONTENT_LENGTH' => '0', 'rack.input' => input))).to be(false)
      end
    end

    def rack_request(overrides = {})
      MastodonRequestThrottle::Request.new(request_env.merge(overrides))
    end

    def routed_request(status_id: '42')
      ActionDispatch::Request.new(request_env.dup).tap { |request| request.path_parameters = { status_id: } }
    end
  end
end
