# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ReportNote do
  describe 'Scopes' do
    describe '.chronological' do
      it 'returns report notes oldest to newest' do
        report = Fabricate(:report)
        note1 = Fabricate(:report_note, report: report)
        note2 = Fabricate(:report_note, report: report)

        expect(report.notes.chronological).to eq [note1, note2]
      end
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
