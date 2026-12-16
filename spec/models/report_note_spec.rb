# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ReportNote do
  describe '.for_report' do
    it 'returns only the selected report’s notes, oldest first' do
      report = Fabricate(:report)
      note1 = Fabricate(:report_note, report:)
      Fabricate(:report_note)
      note2 = Fabricate(:report_note, report:)

      expect(described_class.for_report(report.id)).to eq([note1, note2])
    end
  end

  describe 'Validations' do
    subject { Fabricate.build :report_note }

    describe 'content' do
      it { is_expected.to_not allow_value('').for(:content) }
      it { is_expected.to validate_length_of(:content).is_at_most(described_class::CONTENT_SIZE_LIMIT) }
    end
  end

  describe '.for_report_review' do
    it 'returns only the notes for this report oldest first with the correct authors' do
      report = Fabricate(:report)
      first = Fabricate(:report_note, report: report)
      Fabricate(:report_note)
      last = Fabricate(:report_note, report: report)

      notes = described_class.for_report_review(report.id)

      expect(notes).to eq [first, last]
      expect(notes.map(&:account)).to eq [first.account, last.account]
    end
  end

  it 'rejects an invalid note without touching its report', :aggregate_failures do
    report = Fabricate(:report)
    note = Fabricate.build(:report_note, report:, content: '')

    expect { expect(note.save).to be false }
      .not_to change { report.reload.updated_at }
    expect(note.errors.of_kind?(:content, :blank)).to be true
    expect(described_class.for_report(report.id)).to be_empty
  end

  it 'touches the parent report when its note is saved' do
    report = Fabricate(:report)
    unrelated = Fabricate(:report)

    travel 1.minute do
      expect { Fabricate(:report_note, report:) }
        .to change { report.reload.updated_at }.to(be_within(1.second).of(Time.current))
        .and not_change { unrelated.reload.updated_at }
    end
  end
end
