# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quote, :clean_committed_records, use_transactional_tests: false do
  let(:status) { Fabricate(:status) }
  let(:quote) { described_class.new(status:, quoted_status: Fabricate(:status)).tap(&:save!) }
  let(:quotee) { quote.quoted_account }
  let(:pair_query) { StatusGraphQueries::MentionExists }
  let(:insert) { StatusGraphQueries::InsertMention }

  before do
    expect(ApplicationRecord.lease_connection.open_transactions).to eq(0), 'quote access examples require committed fixtures'
    quote
  end

  it 'commits a silent mention for the quoted author without changing the pending quote', :aggregate_failures do
    time = Time.current.change(usec: 123_456)
    expect(status.mentions).to be_empty
    expect(pair_query).to receive(:call).with(anything, account_id: quotee.id, status_id: status.id, exclude_id: 0).once.ordered.and_wrap_original do |select, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      select.call(db, **binds)
    end
    expect(insert).to receive(:call).with(anything, account_id: quotee.id, status_id: status.id, silent: true, created_at: time.utc, updated_at: time.utc).once.ordered.and_call_original

    mention = travel_to(time, with_usec: true) { quote.ensure_quoted_access }

    expect(quote.reload).to be_pending
    expect(mention.status).to equal(status)
    expect(mention.account).to equal(quotee)
    expect(mention).to be_persisted
    expect(mention).not_to be_changed
    expect(status.mentions.sole).to eq(mention)
    expect(status.active_mentions).to be_empty
    expect(committed_mentions.sole).to have_attributes(id: mention.id, account_id: quotee.id, silent: true, created_at: time, updated_at: time)
  end

  it 'preserves an existing active mention and does not attempt an insert', :aggregate_failures do
    active = status.build_mention(account: quotee).tap(&:save!)
    expect(insert).not_to receive(:call)

    expect(quote.ensure_quoted_access).to be_nil

    expect(status.mentions.sole).to equal(active)
    expect(committed_mentions.sole).to have_attributes(id: active.id, silent: false)
  end

  it 'is idempotent on an already granted silent mention', :aggregate_failures do
    mention = quote.ensure_quoted_access
    expect(insert).not_to receive(:call)

    expect(quote.ensure_quoted_access).to be_nil
    expect(committed_mentions.sole).to have_attributes(id: mention.id, silent: true)
  end

  it 'does not let a mention on another post block access to this quote', :aggregate_failures do
    other_status = Fabricate(:status)
    other_status.build_mention(account: quotee).save!

    expect(quote.ensure_quoted_access).to be_silent
    expect(committed_mentions.sole).to have_attributes(account_id: quotee.id, status_id: status.id, silent: true)
  end

  it 'lets a late active mention win the unique index after the validation SELECT', :aggregate_failures do
    expect(pair_query).to receive(:call).with(anything, account_id: quotee.id, status_id: status.id, exclude_id: 0).once.ordered.and_wrap_original do |select, db, **binds|
      select.call(db, **binds).tap do |exists|
        expect(exists).to be(false)
        commit_active_mention(binds.slice(:account_id, :status_id))
      end
    end
    allow(insert).to receive(:call).with(anything, account_id: quotee.id, status_id: status.id, silent: false, created_at: anything, updated_at: anything).and_call_original
    expect(insert).to receive(:call).with(anything, account_id: quotee.id, status_id: status.id, silent: true, created_at: anything, updated_at: anything).once.ordered.and_call_original

    expect(quote.ensure_quoted_access).to be_nil
    expect(committed_mentions.sole).not_to be_silent
  end

  it 'does not write a mention for a quote without a quoted author' do
    quote.quoted_status = nil
    quote.quoted_account = nil
    quote.save!
    expect(insert).not_to receive(:call)

    expect(quote.ensure_quoted_access).to be_nil
  end

  it 'does not replay an INSERT after losing COMMIT acknowledgement', :aggregate_failures do
    expect(insert).to receive(:call).once.and_call_original
    allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
      commit.call
      raise ActiveRecord::ConnectionFailed, 'lost mention COMMIT acknowledgement'
    end

    expect { quote.ensure_quoted_access }.to raise_error(ActiveRecord::ConnectionFailed, /lost mention COMMIT acknowledgement/)
    expect(committed_mentions.sole).to have_attributes(account_id: quotee.id, silent: true)
    expect(status.mentions.sole.id).to eq(committed_mentions.sole.id)
  end

  it 'joins an enclosing transaction and invalidates a rolled-back mention view', :aggregate_failures do
    ApplicationRecord.transaction do
      expect(quote.ensure_quoted_access).to be_silent
      expect(status.mentions.sole).to be_silent
      expect(committed_mentions).to be_empty
      raise ActiveRecord::Rollback
    end

    expect(status.mentions).to be_empty
    expect(committed_mentions).to be_empty
  end

  it 'rolls back a failed INSERT result without replay', :aggregate_failures do
    expect(insert).to receive(:call).once.and_wrap_original do |write, db, **binds|
      write.call(db, **binds)
      raise IOError, 'lost mention insert result'
    end

    expect { quote.ensure_quoted_access }.to raise_error(IOError, /lost mention insert result/)
    expect(committed_mentions).to be_empty
  end

  it 'keeps the write guard in force' do
    ActiveRecord::Base.while_preventing_writes do
      expect { quote.ensure_quoted_access }.to raise_error(ActiveRecord::ReadOnlyError)
    end
  end

  def commit_active_mention(pair)
    now = Time.current.getutc.floor(6)
    Qsql.direct_source.with(connection_owner: ApplicationRecord, allowed_writes: [insert.label]) do |db|
      db.transaction do
        db.pg.exec("SET LOCAL lock_timeout = '2s'").clear
        insert.call(db, **pair, silent: false, created_at: now, updated_at: now)
      end
    end
  end

  def committed_mentions
    id = status.id
    Thread.new { Mention.for_status(id) }.value
  end
end
