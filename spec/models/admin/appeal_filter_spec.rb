# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Admin::AppealFilter do
  describe '#page' do
    let!(:approved_appeal) { Fabricate(:appeal, approved_at: 10.days.ago) }
    let!(:not_approved_appeal) { Fabricate(:appeal) }

    it 'returns filtered appeals and their count' do
      page = described_class.new(status: 'approved').page(1)

      expect(page).to have_attributes(total_count: 1, to_a: [approved_appeal])
    end

    it 'rejects unknown filters and statuses before querying' do
      expect(AppealQueries::ReviewPage).not_to receive(:call)
      expect { described_class.new(account_id: not_approved_appeal.account_id).page(1) }
        .to raise_error(Mastodon::InvalidParameterError, 'Unknown filter: account_id')
      expect { described_class.new(status: 'undecided').page(1) }
        .to raise_error(Mastodon::InvalidParameterError, 'Unknown status: undecided')
    end
  end
end
