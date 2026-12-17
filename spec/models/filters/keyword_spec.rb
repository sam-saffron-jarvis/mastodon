# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Filters::Keyword do
  it { is_expected.to validate_length_of(:keyword).is_at_most(described_class::KEYWORD_LENGTH_LIMIT) }
  it { is_expected.to validate_presence_of(:keyword) }
end
