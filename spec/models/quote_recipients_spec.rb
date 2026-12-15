# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quotes::Accepted do
  let(:target) { Fabricate(:status) }

  it 'counts and pages only the accepted quotes of that target in quote ID order' do
    first = Fabricate(:quote, state: :accepted, quoted_status: target)
    Fabricate(:quote, state: :pending, quoted_status: target)
    Fabricate(:quote, state: :accepted)
    second = Fabricate(:quote, state: :accepted, quoted_status: target)
    Fabricate(:quote, state: :revoked, quoted_status: target)
    last = Fabricate(:quote, state: :accepted, quoted_status: target)

    batches = []
    described_class.each_recipient_batch(target.id, limit: 2) do |batch|
      batches << batch.map { |row| [row.account_id, row.status_id] }
    end

    expect(batches).to eq([[[first.account_id, first.status_id], [second.account_id, second.status_id]], [[last.account_id, last.status_id]]])
    expect(described_class.count(target.id)).to eq(3)
  end

  it 'does not enqueue an empty batch after the last full page' do
    Fabricate(:quote, state: :accepted, quoted_status: target)
    expect { |probe| described_class.each_recipient_batch(target.id, limit: 1, &probe) }.to yield_control.once
  end
end
