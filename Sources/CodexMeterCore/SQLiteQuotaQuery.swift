public enum SQLiteQuotaQuery {
    public static let recentAggregateHeaders = """
    select ts || char(9) || feedback_log_body from logs
    where target in ('codex_http_client::default_client', 'codex_client::default_client')
      and (instr(feedback_log_body, 'x-codex-primary-' || 'used-percent') > 0
        or instr(feedback_log_body, 'x-codex-secondary-' || 'used-percent') > 0)
    order by ts desc, ts_nanos desc, id desc
    limit 100;
    """
}
