# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Mastodon::RequestToken, :clean_committed_records, use_transactional_tests: false do
  let(:source) { Mastodon::QsqlRuntime::StandaloneSource.new(pool_size: 2, allowed_writes: Rails.configuration.qsql.allowed_writes).tap(&:validate_allowed_writes!) }
  let(:model) { Doorkeeper::AccessToken }
  let(:token) { Fabricate(:access_token) }
  let(:credential) { token.token }
  let(:query) { DoorkeeperQueries::AccessTokenQueries::FindByToken }

  before do
    credential
    allow(Qsql).to receive(:source).and_return(source)
  end

  after { source.disconnect! }

  it 'shares a single SELECT, not a mutable access token', :aggregate_failures do
    expect(query).to receive(:call).once.and_call_original
    described_class.during_request do
      first = model.by_token(credential)
      first.token.replace('mutated')
      first.revoked_at = Time.current
      second = model.by_token(credential)
      expect(second.token).to eq(credential)
      expect(second).not_to be_revoked
      expect(second.id).to eq(token.id)
    end
  end

  it 'does not satisfy another credential from the first result, and caches a miss' do
    expect(query).to receive(:call).twice.and_call_original
    described_class.during_request do
      expect(model.by_token(credential)).to be_present
      2.times { expect(model.by_token('never-issued')).to be_nil }
    end
  end

  it 'observes a revocation from another checkout on the following request' do
    described_class.during_request do
      expect(model.by_token(credential)).not_to be_revoked
      Fiber.new { token.revoke }.resume
      expect(model.by_token(credential)).not_to be_revoked
    end
    described_class.during_request { expect(model.by_token(credential)).to be_revoked }
  end

  it 'invalidates after a transaction writes on this request' do
    described_class.during_request do
      expect(model.by_token(credential)).not_to be_revoked
      source.transaction { token.revoke }
      expect(model.by_token(credential)).to be_revoked
    end
  end

  it 'does not reuse a primary read in a transaction, reader role or subsequent job' do
    expect(query).to receive(:call).exactly(4).times.and_call_original
    expect do
      described_class.during_request do
        model.by_token(credential)
        source.transaction { model.by_token(credential) }
        Mastodon::QsqlRuntime.with_role(:reading) { model.by_token(credential) }
        raise IOError, 'client closed'
      end
    end.to raise_error(IOError)
    model.by_token(credential)
  end
end
