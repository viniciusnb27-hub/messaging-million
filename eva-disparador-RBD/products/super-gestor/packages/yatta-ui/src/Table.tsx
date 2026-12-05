import type { HTMLAttributes, TableHTMLAttributes } from "react";
import { cn } from "./cn.js";

export function Table(props: TableHTMLAttributes<HTMLTableElement>) {
  return (
    <div className="yatta-table-scroll">
      <table {...props} className={cn("yatta-table", props.className)} />
    </div>
  );
}
export function TableHead(props: HTMLAttributes<HTMLTableSectionElement>) {
  return <thead {...props} />;
}
export function TableBody(props: HTMLAttributes<HTMLTableSectionElement>) {
  return <tbody {...props} />;
}
export function TableRow(props: HTMLAttributes<HTMLTableRowElement>) {
  return <tr {...props} />;
}
export function TableHeader(props: HTMLAttributes<HTMLTableCellElement>) {
  return <th {...props} />;
}
export function TableCell(props: HTMLAttributes<HTMLTableCellElement>) {
  return <td {...props} />;
}
