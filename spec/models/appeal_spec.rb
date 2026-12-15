# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Appeal do
  describe 'Validations' do
    subject { Fabricate.build :appeal, strike: Fabricate(:account_warning) }

    it { is_expected.to validate_length_of(:text).is_at_most(described_class::TEXT_LENGTH_LIMIT) }

    context 'with a strike created too long ago' do
      let(:strike) { Fabricate.build :account_warning, created_at: (AccountWarning::APPEAL_WINDOW * 2).ago }

      it { is_expected.to_not allow_values(strike).for(:strike).against(:base).on(:create) }
    end
  end

  describe 'Query methods' do
    describe '#pending?' do
      subject { Fabricate.build :appeal, approved_at:, rejected_at: }

      context 'with not approved and not rejected' do
        let(:approved_at) { nil }
        let(:rejected_at) { nil }

        it { expect(subject).to be_pending }
      end

      context 'with approved and rejected' do
        let(:approved_at) { 1.day.ago }
        let(:rejected_at) { 1.day.ago }

        it { expect(subject).to_not be_pending }
      end

      context 'with approved and not rejected' do
        let(:approved_at) { 1.day.ago }
        let(:rejected_at) { nil }

        it { expect(subject).to_not be_pending }
      end

      context 'with not approved and rejected' do
        let(:approved_at) { nil }
        let(:rejected_at) { 1.day.ago }

        it { expect(subject).to_not be_pending }
      end
    end

    describe '#approved?' do
      subject { Fabricate.build :appeal, approved_at: }

      context 'with not approved' do
        let(:approved_at) { nil }

        it { expect(subject).to_not be_approved }
      end

      context 'with approved' do
        let(:approved_at) { 1.day.ago }

        it { expect(subject).to be_approved }
      end
    end

    describe '#rejected?' do
      subject { Fabricate.build :appeal, rejected_at: }

      context 'with not rejected' do
        let(:rejected_at) { nil }

        it { expect(subject).to_not be_rejected }
      end

      context 'with rejected' do
        let(:rejected_at) { 1.day.ago }

        it { expect(subject).to be_rejected }
      end
    end
  end

  describe 'Scopes' do
    describe '.approved' do
      let(:approved_appeal) { Fabricate(:appeal, approved_at: 10.days.ago) }
      let(:not_approved_appeal) { Fabricate(:appeal, approved_at: nil) }

      it 'finds the correct records' do
        results = described_class.approved
        expect(results).to eq([approved_appeal])
      end
    end

    describe '.rejected' do
      let(:rejected_appeal) { Fabricate(:appeal, rejected_at: 10.days.ago) }
      let(:not_rejected_appeal) { Fabricate(:appeal, rejected_at: nil) }

      it 'finds the correct records' do
        results = described_class.rejected
        expect(results).to eq([rejected_appeal])
      end
    end

    describe '.pending' do
      let(:approved_appeal) { Fabricate(:appeal, approved_at: 10.days.ago) }
      let(:rejected_appeal) { Fabricate(:appeal, rejected_at: 10.days.ago) }
      let(:pending_appeal) { Fabricate(:appeal, rejected_at: nil, approved_at: nil) }

      it 'finds the correct records' do
        results = described_class.pending
        expect(results).to eq([pending_appeal])
      end
    end
  end

  describe 'moderation review pages' do
    it 'counts and pages only the requested state, loading the strike and its moderator' do
      oldest = Fabricate(:appeal)
      newest = Fabricate(:appeal)
      Fabricate(:appeal, approved_at: 1.day.ago)
      Fabricate(:appeal, rejected_at: 1.day.ago)
      allow(Kaminari.config).to receive(:default_per_page).and_return(1)

      filter = Admin::AppealFilter.new(status: 'pending')
      page = filter.page(1)

      expect(described_class.pending_count).to eq 2
      expect(page).to have_attributes(total_count: 2, to_a: [newest])
      expect(page.first.strike.account).to eq newest.strike.account
      expect(filter.page(2).to_a).to eq [oldest]
    end
  end

  describe 'competing moderation decisions' do
    it 'does not let a stale moderator reject an already approved appeal' do
      appeal = Fabricate(:appeal)
      stale = described_class.find(appeal.id)
      approver = Fabricate(:account)

      appeal.approve!(approver)

      expect { stale.reject!(Fabricate(:account)) }.to raise_error(Mastodon::NotPermittedError)
      expect(appeal.reload).to have_attributes(approved_by_account_id: approver.id, rejected_at: nil)
    end
  end
end
