# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quote, :clean_committed_records, use_transactional_tests: false do
  let(:status) { Fabricate(:status) }
  let(:target) { Fabricate(:status) }

  it 'adjusts the target count after creating an accepted quote and destroying it' do
    quote = nil
    expect { quote = described_class.new(status:, quoted_status: target, state: :accepted).tap(&:save!) }
      .to change { target.reload.quotes_count }.from(0).to(1)

    expect { quote.destroy }.to change { target.reload.quotes_count }.from(1).to(0)
  end

  it 'uses the final save on the same instance when an edit resets approval and saves again' do
    quote = described_class.new(status:, quoted_status: target, state: :accepted).tap(&:save!)
    expect(target.reload.quotes_count).to eq(1)
    ApplicationRecord.transaction do
      quote.state = :pending
      quote.save!
      quote.save!
    end

    expect(quote.reload).to be_pending
    expect(target.reload.quotes_count).to eq(1)
  end

  it 'counts a pending quote accepted before its creation commits only once' do
    ApplicationRecord.transaction do
      quote = described_class.new(status:, quoted_status: target).tap(&:save!)
      quote.accept!
      quote.save!
    end

    expect(target.reload.quotes_count).to eq(1)
  end

  it 'preserves an earlier counter update if a later savepoint rolls back' do
    quote = described_class.new(status:, quoted_status: target, state: :accepted).tap(&:save!)
    ApplicationRecord.transaction do
      quote.state = :pending
      quote.save!
      ApplicationRecord.transaction(requires_new: true) do
        quote.save!
        raise ActiveRecord::Rollback
      end
    end

    expect(quote.reload).to be_pending
    expect(target.reload.quotes_count).to eq(0)
  end

  it 'leaves counters alone when an accepted legacy quote is revoked' do
    quote = described_class.new(status:, quoted_status: target, state: :accepted, legacy: true).tap(&:save!)

    expect { quote.reject! }.to change { quote.reload.state }.from('accepted').to('revoked')
      .and not_change { target.reload.quotes_count }.from(1)
  end

  it 'still decrements on a pending-to-rejected transition exactly as stock does', :aggregate_failures do
    described_class.new(status:, quoted_status: target, state: :accepted).tap(&:save!)
    pending = described_class.new(status: Fabricate(:status), quoted_status: target).tap(&:save!)

    expect { pending.reject! }.to change { pending.reload.state }.from('pending').to('rejected')
      .and change { target.reload.quotes_count }.from(1).to(0)

    expect { pending.reject! }.not_to change { target.reload.quotes_count }
  end

  it 'does not decrement on destruction of a non-accepted quote' do
    described_class.new(status:, quoted_status: target, state: :accepted).tap(&:save!)
    pending = described_class.new(status: Fabricate(:status), quoted_status: target).tap(&:save!)

    expect { pending.destroy }.not_to change { target.reload.quotes_count }.from(1)
  end

  it 'destroys the quote notification, not a notification with the same activity id for another type', :aggregate_failures do
    quote = described_class.new(status:, quoted_status: target, state: :accepted).tap(&:save!)
    quote_notification = Fabricate(:notification, account: target.account, activity: quote, type: :quote)
    status_notification = Fabricate(:notification, account: target.account, activity: status, type: :status)

    quote.destroy

    expect(Notifications.lookup(quote_notification.id)).to be_nil
    expect(Notifications.lookup(status_notification.id)).to eq(status_notification)
  end

  it 'leaves the incoming quoted status link nullified when the target is destroyed' do
    quote = described_class.new(status:, quoted_status: target, state: :accepted).tap(&:save!)

    expect { target.destroy! }.to change { quote.reload.quoted_status_id }.from(target.id).to(nil)
      .and not_change { quote.reload.status_id }.from(status.id)
  end

  it 'restores the quote as an unsaved draft after a rolled back insert', :aggregate_failures do
    quote = described_class.new(status:, quoted_status: target, state: :accepted)
    generated_id = nil
    ApplicationRecord.transaction do
      quote.save!
      generated_id = quote.id
      expect(quote).to be_persisted
      raise ActiveRecord::Rollback
    end

    expect(quote).to be_new_record
    expect(quote.id).to be_nil
    expect(described_class.find_by(id: generated_id)).to be_nil
    expect(target.reload.quotes_count).to eq(0)
  end

  it 'keeps a rolled back destruction persisted and leaves its notification and counter intact', :aggregate_failures do
    quote = described_class.new(status: status, quoted_status: target, state: :accepted).tap(&:save!)
    notification = Fabricate(:notification, account: target.account, activity: quote, type: :quote)
    ApplicationRecord.transaction do
      quote.destroy
      expect(quote).to be_destroyed
      expect(Notifications.lookup(notification.id)).to be_nil
      raise ActiveRecord::Rollback
    end

    expect(quote).to be_persisted
    expect(described_class.find(quote.id)).to be_accepted
    expect(Notifications.lookup(notification.id)).to eq(notification)
    expect(target.reload.quotes_count).to eq(1)
  end
end
