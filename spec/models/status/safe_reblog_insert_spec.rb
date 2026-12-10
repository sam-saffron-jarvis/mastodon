# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Status::SafeReblogInsert, :clean_committed_records, use_transactional_tests: false do
  subject(:reblog) { account.statuses.build(reblog: target, text: '', visibility: :public) }

  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:status) }
  let(:statement) { NativeReblogWriteQueries::InsertGuarded }

  before do
    Status.with_connection(prevent_permanent_checkout: true) do
      Qsql.source.with(connection_owner: Status) { |db| statement.compile!(db) }
    end
    allow(statement).to receive(:call).and_call_original
    allow(Status).to receive(:_compile_reblog_insert).and_call_original
  end

  it 'returns the database Snowflake ID from the unprepared insert on the Rails save transaction' do
    allow(statement).to receive(:call).and_wrap_original do |insert, db, **binds|
      connection = Status.connection_pool.active_connection
      expect(db.pg).to equal(connection.instance_variable_get(:@raw_connection))
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(db.prepare?).to be(false)

      transaction_ms = connection.select_value("SELECT (date_part('epoch', now()) * 1000)::bigint")
      insert.call(db, **binds).tap { |id| expect(id >> 16).to eq(transaction_ms) }
    end

    boost = account.statuses.create!(reblog: target, text: '', visibility: :public) do |draft|
      draft.native_guarded_reblog_insert = true
    end

    expect(statement).to have_received(:call).once
    expect(boost.reload).to have_attributes(account_id: account.id, reblog_of_id: target.id, text: '', visibility: 'public')
    expect(boost.conversation).to have_attributes(parent_status_id: boost.id, parent_account_id: account.id)
  end

  it 'keeps unmarked reblogs on the stock guard' do
    expect { reblog.save! }.to change { target.reblogs.count }.by(1)
    expect(statement).not_to have_received(:call)
    expect(Status).to have_received(:_compile_reblog_insert).once
  end

  it 'keeps explicit IDs on the stock guard even when marked' do
    explicit_id = Mastodon::Snowflake.id_at(1.day.ago)
    reblog.id = explicit_id
    reblog.native_guarded_reblog_insert = true

    reblog.save!

    expect(reblog.reload.id).to eq(explicit_id)
    expect(statement).not_to have_received(:call)
    expect(Status).to have_received(:_compile_reblog_insert).once
  end

  %i(discarded deleted).each do |target_state|
    it "raises the stock foreign-key error without retry when the target is #{target_state} during save" do
      reblog.native_guarded_reblog_insert = true

      # Change the target after validation, just before the guarded INSERT.
      allow(reblog).to receive(:attributes_with_values).and_wrap_original do |attributes, attribute_names|
        relation = Status.unscoped.where(id: target.id)
        target_state == :discarded ? relation.update_all(deleted_at: Time.current) : relation.delete_all
        attributes.call(attribute_names)
      end

      conversation_count = Conversation.count
      expect { reblog.save! }.to raise_error(ActiveRecord::InvalidForeignKey, "(reblog_of_id)=(#{target.id}) is not present in table \"statuses\"")
      expect(statement).to have_received(:call).once
      expect(Status).not_to have_received(:_compile_reblog_insert)
      expect(Conversation.count).to eq(conversation_count)
      expect(target.reload).not_to be_discarded
      expect(target.reblogs).to be_empty
    end
  end
end
