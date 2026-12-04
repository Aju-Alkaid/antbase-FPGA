`timescale 1ns / 1ps
module tb_camera_fifo;
    localparam WORDS=1200;
    reg source_clk=0, clk=0, rst_n=0;
    always #7 source_clk=~source_clk;
    always #5 clk=~clk;
    reg [25:0] source_data=0;
    reg source_valid=0, ready=0;
    wire source_ready, valid;
    wire [25:0] data;
    camera_fifo #(.DEPTH(64)) dut (.*);
    int received, count, seed=0;
    reg stalled, drain=0, saw_full=0;
    reg [25:0] pending;
    always @(posedge source_clk)
        if (rst_n && source_valid && !source_ready) saw_full<=1;
    always @(negedge clk) begin
        count <= count+1;
        ready <= rst_n && drain && (count%7<5);
    end
    always @(posedge clk) begin
        if (!rst_n) begin
            stalled=0;
            received=0;
        end else begin
            if (stalled && (!valid || data!==pending)) $fatal(1,"Unstable FIFO output");
            stalled=valid && !ready;
            pending=data;
            if (valid && ready) begin
                if (data!==26'(seed+received)) $fatal(1,"Word %0d got %h",received,data);
                received++;
            end
        end
    end
    task automatic transmit(input int start_word,n);
        for (int i=0; i<n; i++) begin
            @(negedge source_clk);
            source_valid=1;
            source_data=26'(start_word+i);
            do @(posedge source_clk); while (!source_ready);
        end
        @(negedge source_clk);
        source_valid=0;
    endtask
    initial begin
        count=0;
        repeat (30) @(negedge source_clk);
        rst_n=1;
        transmit(100,32);
        wait(valid);
        repeat (6) @(negedge source_clk);
        rst_n=0;
        repeat (30) @(negedge source_clk);
        if (valid) $fatal(1,"FIFO valid during reset");
        seed=2000;
        rst_n=1;
        fork
            transmit(seed,WORDS);
            begin
                repeat (150) @(negedge source_clk);
                drain=1;
            end
        join
        wait(received==WORDS);
        repeat (20) @(negedge clk);
        if (valid || !saw_full || received!=WORDS) $fatal(1,"FIFO final state or backpressure coverage");
        $display("TB_CAMERA_FIFO_PASS words=%0d",received);
        $finish;
    end
    initial begin
        #500_000;
        $fatal(1,"FIFO timeout at %0d",received);
    end
endmodule
