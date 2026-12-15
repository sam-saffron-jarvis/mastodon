# frozen_string_literal: true

module RuleQueries
  extend Qsql::Queries

  COLUMNS = 'id, deleted_at, hint, priority, text, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM rules WHERE id = :id LIMIT 1"
  All = many "SELECT #{COLUMNS} FROM rules ORDER BY priority ASC, id ASC"
  Kept = many "SELECT #{COLUMNS} FROM rules WHERE deleted_at IS NULL ORDER BY priority ASC, id ASC"
  WithDiscardedByIds = many("SELECT #{COLUMNS} FROM rules WHERE id = ANY(:ids::bigint[]) ORDER BY priority ASC, id ASC").skip_if_empty(:ids)
  CountReferenced = value 'SELECT COUNT(*) FROM rules WHERE id = ANY(:ids::bigint[])'
  Count = value 'SELECT COUNT(*) FROM rules'
  KeptExists = value 'SELECT 1 AS one FROM rules WHERE deleted_at IS NULL LIMIT 1'

  Insert = one <<~SQL
    INSERT INTO rules (deleted_at, hint, priority, text, created_at, updated_at)
    VALUES (:deleted_at, :hint, :priority, :text, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE rules SET deleted_at = :deleted_at, hint = :hint, priority = :priority, text = :text, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM rules WHERE id = :id'
end

module RuleTranslationQueries
  extend Qsql::Queries

  COLUMNS = 'id, hint, language, text, rule_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM rule_translations WHERE id = :id LIMIT 1"
  ByRuleId = many "SELECT #{COLUMNS} FROM rule_translations WHERE rule_id = :rule_id ORDER BY language ASC, id ASC"
  ForRules = many(<<~SQL).group_by(:rule_id).skip_if_empty(:ids)
    SELECT #{COLUMNS} FROM rule_translations WHERE rule_id = ANY(:ids::bigint[])
    ORDER BY rule_id ASC, language ASC, id ASC
  SQL
  ByLanguageLength = many "SELECT #{COLUMNS} FROM rule_translations ORDER BY LENGTH(language) DESC, id ASC"
  ForLocale = many "SELECT #{COLUMNS} FROM rule_translations WHERE language = :language ORDER BY id ASC"
  ByRuleIdForLocale = many <<~SQL
    SELECT #{COLUMNS} FROM rule_translations
    WHERE rule_id = :rule_id AND language = :language
    ORDER BY LENGTH(language) DESC, id ASC
  SQL
  Languages = column <<~SQL
    SELECT DISTINCT t.language FROM rule_translations t
    JOIN rules r ON r.id = t.rule_id
    WHERE r.deleted_at IS NULL
    ORDER BY t.language ASC
  SQL
  Count = value 'SELECT COUNT(*) FROM rule_translations'

  ExistsByRuleAndLanguage = value <<~SQL
    SELECT 1 AS one FROM rule_translations WHERE rule_id = :rule_id AND language = :language AND id <> :except_id LIMIT 1
  SQL

  Insert = one <<~SQL
    INSERT INTO rule_translations (hint, language, text, rule_id, created_at, updated_at)
    VALUES (:hint, :language, :text, :rule_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE rule_translations SET hint = :hint, language = :language, text = :text, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM rule_translations WHERE id = :id'
  DeleteByRuleId = exec 'DELETE FROM rule_translations WHERE rule_id = :rule_id'
end
