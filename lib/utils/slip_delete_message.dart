/// V0.9.24：报销单流水（支出 / 报销收款 / 结清差额）允许从流水列表直接删除，
/// 但删除会连同整张报销单一起清掉，所以这些入口必须用带说明的确认框。
const String slipDeleteConfirmTitle = '删除报销单流水';

const String slipDeleteConfirmMessage =
    '该流水属于报销单，删除会连同整张报销单一起删掉（单据内的收款、结清流水一并删除，其他支出会解绑保留为普通支出），删除后不可恢复。';
