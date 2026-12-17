# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeTimeline::QueryBatch do
  let(:database) { double(:database) }

  it 'uses the database pipeline by default when selected' do
    batch = Object.new
    allow(database).to receive(:pipeline).and_yield(batch)

    expect(described_class.run(database, pipelined: true, &:itself)).to equal(batch)
  end

  it 'executes each statement directly and exposes the decoded value when pipelining is off' do
    statement = double(:statement)
    allow(statement).to receive(:call).with(database, ids: [1]).and_return([:row])
    allow(statement).to receive(:call).with(database, ids: []).and_return([])

    first, second = described_class.run(database, pipelined: false) do |batch|
      [batch.call(statement, ids: [1]), batch.call(statement, ids: [])]
    end

    expect(first.value).to eq([:row])
    expect(second.value).to eq([])
  end
end
