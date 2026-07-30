import { CheckCheck } from "lucide-react";

import type { TimelineProcessedReceipts } from "@/features/messages/types";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/shared/ui/tooltip";

export function MessageProcessedReceipts({
  receipts,
}: {
  receipts: TimelineProcessedReceipts;
}) {
  const label =
    receipts.total === undefined
      ? `Processed by ${receipts.count}`
      : `Processed by ${receipts.count}/${receipts.total}`;
  const names = receipts.users.map((user) => user.displayName).join(", ");

  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <span
          aria-label={label}
          className="mt-1 inline-flex w-fit items-center gap-1 text-xs text-muted-foreground"
          data-testid="message-processed-receipts"
          role="status"
        >
          <CheckCheck aria-hidden="true" className="size-3.5" />
          {label}
        </span>
      </TooltipTrigger>
      <TooltipContent>{names}</TooltipContent>
    </Tooltip>
  );
}
