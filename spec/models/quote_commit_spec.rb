# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Quote commits on the standalone writer', :clean_committed_records, use_transactional_tests: false do
  let(:source) do
    Mastodon::QsqlRuntime::StandaloneSource.new(pool_size: 1, allowed_writes: Rails.application.config.qsql.allowed_writes).tap(&:validate_allowed_writes!)
  end
  let(:author) { Fabricate(:account) }
  let(:target) { Fabricate(:status) }
  let(:draft) { Status.new(account: author, text: 'My comment') }
  let(:pending) { Quotes::Draft.attach(draft, target) }
  let(:limiter) { RateLimiter.new(author, family: :statuses) }

  def remaining
    limiter.to_headers.fetch('X-RateLimit-Remaining').to_i
  end

  before do
    pending
    allow(Qsql).to receive(:source).and_return(source)
  end

  after { source.disconnect! }

  it 'neither refunds the rate nor fires the webhook when the commit response is lost on a live connection' do
    before = remaining
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_call_original
    original = source.with(&:pg)
    allow(original).to receive(:exec).and_wrap_original do |exec, sql, *args, &block|
      result = exec.call(sql, *args, &block)
      raise IOError, 'receipt lost' if sql == 'COMMIT'

      result
    end

    expect { Quotes::Creation.persist_pending!(draft, pending, rate_limit: true) }.to raise_error(IOError, 'receipt lost')
    expect(remaining).to eq(before - 1)
    expect(Quote.find_by!(status_id: draft.id)).to be_pending
    expect(Status.find(draft.id).uri).to be_nil
    expect(original).to be_finished
  end

  it 'refunds a real server rejection at COMMIT and keeps the healthy connection' do
    before = remaining
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    original = source.with(&:pg)
    expect do
      source.transaction do |db|
        db.pg.exec('CREATE TEMP TABLE deferred_quote_check (n integer UNIQUE DEFERRABLE INITIALLY DEFERRED) ON COMMIT DROP').clear
        db.pg.exec('INSERT INTO deferred_quote_check VALUES (1), (1)').clear
        Quotes::Creation.persist_pending!(draft, pending, rate_limit: true)
        expect(remaining).to eq(before - 1)
      end
    end.to raise_error(Mastodon::Persistence::RecordNotUnique)
    expect(source.with(&:pg)).to equal(original)
    expect(remaining).to eq(before)
    expect(draft).to be_new_record
    expect(draft.quote).to be_new_record
    expect(Quote.count).to eq(0)
  end

  it 'restores the draft and reservation when a real outer transaction aborts before commit' do
    before = remaining
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect do
      source.transaction do
        Quotes::Creation.persist_pending!(draft, pending, rate_limit: true)
        expect(remaining).to eq(before - 1)
        raise IOError, 'before commit'
      end
    end.to raise_error(IOError, 'before commit')
    expect(remaining).to eq(before)
    expect(draft).to be_new_record
    expect(draft.quote).to be_new_record
    expect(Quote.count).to eq(0)
  end
end
